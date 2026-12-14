import AppKit
import CormorantBrowser
import CormorantCore
import CormorantLiveFolders
import SwiftUI

extension EnvironmentValues {
    /// The sidebar these views are in is on screen: the docked one while it's shown, the one that
    /// slides out always. A live folder refreshes only while it's seen.
    @Entry var sidebarIsOnScreen: Bool = true
}

/// A live folder at the top of the pinned list: its header, then (open) its pull requests, or a
/// row to sign in. Open or closed is this Mac's alone.
struct LiveFolderSection: View {
    let folder: LiveFolder
    let context: SidebarContext
    /// The Space's page is the one in front (its neighbours wait beside it for a swipe).
    let isActivePage: Bool
    @AppStorage private var isOpen: Bool
    @State private var countsAsOnScreen = false
    @Environment(LiveFolders.self) private var liveFolders
    @Environment(\.sidebarIsOnScreen) private var sidebarIsOnScreen

    init(folder: LiveFolder, context: SidebarContext, isActivePage: Bool) {
        self.folder = folder
        self.context = context
        self.isActivePage = isActivePage
        _isOpen = AppStorage(wrappedValue: true, "liveFolderOpen.\(folder.id.uuidString)")
    }

    var body: some View {
        VStack(spacing: 2) {
            LiveFolderHeader(folder: folder, store: context.store, isOpen: $isOpen, holdsShown: holdsShown)
                .sidebarDrag(.liveFolder(folder.id))
            if isOpen {
                LiveFolderContents(folder: folder, context: context)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .onAppear(perform: updateOnScreen)
        .onChange(of: isOnScreen) { updateOnScreen() }
        .onDisappear {
            if countsAsOnScreen { liveFolders.setOnScreen(folder.id, false) }
            countsAsOnScreen = false
        }
    }

    private var isOnScreen: Bool { isOpen && isActivePage && sidebarIsOnScreen }

    /// Closed on the tab on screen, drawn as one of its rows (not listed), the folder shows that it holds it.
    private var holdsShown: Bool {
        guard !isOpen, let shown = context.shownTabID else { return false }
        return context.store.state.tab(shown)?.liveFolderID == folder.id && liveFolders.tabsShownAsRows.contains(shown)
    }

    private func updateOnScreen() {
        guard isOnScreen != countsAsOnScreen else { return }
        countsAsOnScreen = isOnScreen
        liveFolders.setOnScreen(folder.id, isOnScreen)
    }
}

/// The folder's name on its glyph; once the list is old, a clock and how old at the end. Its menu
/// says when it last updated (and why not since), and has Refresh and Live Folder Settings.
private struct LiveFolderHeader: View {
    let folder: LiveFolder
    let store: BrowserStore
    @Binding var isOpen: Bool
    let holdsShown: Bool
    @State private var hovering = false
    @Environment(\.openWindow) private var openWindow
    @Environment(LiveFolders.self) private var liveFolders
    @Environment(SettingsNavigation.self) private var settingsNavigation
    @Environment(\.openSettings) private var openSettings
    @Environment(\.sidebarRow) private var row

    var body: some View {
        // Said again each minute, so the age and the menu's "Updated" keep up.
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            let status = liveFolders.status(folder.id)
            HStack(spacing: row.spacing) {
                LiveFolderGlyph(icon: folder.icon, isOpen: isOpen)
                Text(verbatim: folder.name)
                    .lineLimit(1)
                    .fontWeight(row.folderWeight)
                Spacer(minLength: 0)
                if liveFolders.isOld(folder.id) {
                    HStack(spacing: 4) {
                        Octicon.clock.image(size: 12)
                        if let age = LiveFolderWording.age(status.lastSuccessAt, now: timeline.date) {
                            Text(age).monospacedDigit()
                        }
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .help(LiveFolderWording.status(status, isRefreshing: false, now: timeline.date))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(LiveFolderWording.updated(status.lastSuccessAt, now: timeline.date))
                }
            }
            .rowStyle(isActive: holdsShown, hovering: hovering)
            .onHover { hovering = $0 }
            .onTapGesture { withAnimation(.snappy(duration: 0.22)) { isOpen.toggle() } }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityValue(isOpen ? "Open" : "Closed")
            .contextMenu {
                Button {} label: {
                    Text(LiveFolderWording.updated(status.lastSuccessAt, now: .now))
                    if let problem = status.problem {
                        Text(problem.explanation())
                    } else if status.hidesSingleSignOnOrganizations {
                        Text("An organization needs single sign-on, so its pull requests are missing.")
                    }
                }
                .disabled(true)
                if let url = LiveFolderWording.singleSignOnURL(status) {
                    Button("Authorize Single Sign-On") { openGitHubPage(url, store: store, openWindow: openWindow) }
                }
                Button("Refresh") { Task { await liveFolders.refresh(folder.id, force: true) } }
                    .disabled(!liveFolders.isSignedIn || liveFolders.refreshing.contains(folder.id))
                Button("Live Folder Settings") {
                    settingsNavigation.page = .liveFolders
                    openSettings()
                }
            }
        }
    }
}

/// The folder glyph in the Space's color, with the source's mark on it, or the symbol chosen for it.
struct LiveFolderGlyph: View {
    let icon: String?
    let isOpen: Bool

    var body: some View {
        FolderGlyph(isOpen: isOpen) { width in
            if let icon {
                FolderSymbol(icon: icon, folderWidth: width)
            } else {
                // The source's mark on the folder's face, which tips back with it as it opens.
                Octicon.markGitHub.image(size: 8 * width / 18).foregroundStyle(.white)
            }
        }
        .accessibilityHidden(true)
    }
}

/// What an open folder holds: its pull requests, or why it has none.
private struct LiveFolderContents: View {
    let folder: LiveFolder
    let context: SidebarContext
    @Environment(LiveFolders.self) private var liveFolders
    @Environment(\.sidebarRow) private var row

    var body: some View {
        let status = liveFolders.status(folder.id)
        let rows = liveFolders.rows(folder)
        if !liveFolders.isSignedIn || status.problem == .signInExpired {
            SignInRow()
        }
        if liveFolders.isSignedIn {
            ForEach(rows) { pullRequest in
                PullRequestRow(pullRequest: pullRequest, folder: folder, context: context)
            }
            if rows.isEmpty {
                let note = if status.lastSuccessAt == nil, liveFolders.refreshing.contains(folder.id) { "Loading" }
                    else if status.lastSuccessAt != nil { "No open pull requests" }
                    else { status.problem.map { $0.explanation() } ?? "Loading" }
                if status.problem != .signInExpired {
                    Text(note)
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // Under the pull requests' titles: past their padding, icon and spacing.
                        .padding(.leading, row.indent + SidebarRow.padding + row.folderWidth + row.spacing)
                        .padding(.vertical, 6)
                }
            }
        }
    }
}

/// Signed out (or the sign-in stopped working): a row that brings up GitHub's sign-in.
private struct SignInRow: View {
    @State private var hovering = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.sidebarRow) private var row

    var body: some View {
        HStack(spacing: row.spacing) {
            Image(systemName: "person.crop.circle.badge.plus")
                .frame(width: row.folderWidth)
            Text("Sign In to GitHub")
            Spacer(minLength: 0)
        }
        .foregroundStyle(.secondary)
        .rowStyle(isActive: false, hovering: hovering)
        .padding(.leading, row.indent)
        .onHover { hovering = $0 }
        .onTapGesture { openWindow(id: GitHubSignInView.windowID) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// A pull request: its PR octicon, title, then where it is and its marks (stack, review, checks).
/// A click opens it in a tab in the folder's Space, or goes to the tab already on it.
private struct PullRequestRow: View {
    let pullRequest: GitHubPullRequest
    let folder: LiveFolder
    let context: SidebarContext
    @State private var hovering = false
    @Environment(LiveFolders.self) private var liveFolders
    @Environment(\.sidebarRow) private var row

    var body: some View {
        // The row's own tab is on screen, whatever page of the pull request it's on.
        let shownTab = context.shownTabID.flatMap { context.store.state.tab($0) }
        let isShown = shownTab?.liveFolderID == folder.id && shownTab?.liveFolderItemID == pullRequest.id
        let kind = GitHubColor.kind(pullRequest)
        HStack(alignment: .firstTextBaseline, spacing: row.spacing) {
            kind.octicon.image(size: 14)
                .foregroundStyle(kind.color)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2.5 }
                .frame(width: row.folderWidth)
                .help(LiveFolderWording.kindLabel(pullRequest))
            VStack(alignment: .leading, spacing: 0) {
                // Written by whoever opened the pull request: never read as Markdown.
                Text(verbatim: pullRequest.title)
                    .lineLimit(1)
                    .foregroundStyle(pullRequest.isDraft || pullRequest.isMerged ? .secondary : .primary)
                    .fontWeight(isShown ? .medium : .regular)
                HStack(spacing: 6) {
                    Text(verbatim: LiveFolderWording.subtitle(pullRequest))
                        .lineLimit(1)
                        .foregroundStyle(.tertiary)
                    Spacer(minLength: 2)
                    PullRequestMarks(pullRequest: pullRequest)
                }
                .font(.system(size: row.subtitleSize))
            }
        }
        .rowStyle(isActive: isShown, hovering: hovering)
        .padding(.leading, row.indent)
        .onHover { hovering = $0 }
        .onTapGesture {
            guard pullRequest.hasGitHubURL else { return }
            context.store.openLiveFolderItem(pullRequest.url, item: pullRequest.id, inLiveFolder: folder.id)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: pullRequest.title))
        .accessibilityValue(LiveFolderWording.accessibilityValue(pullRequest))
        .accessibilityAddTraits(isShown ? [.isButton, .isSelected] : .isButton)
        .contextMenu {
            Button("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([pullRequest.url as NSURL])
            }
            Button("Copy Reference") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(LiveFolderWording.reference(pullRequest), forType: .string)
            }
            ShareLink(item: pullRequest.url) { Text("Share") }
            Menu("Hide from Folder") {
                ForEach(HideDuration.allCases, id: \.self) { duration in
                    Button(duration.title) {
                        withAnimation(.snappy(duration: 0.2)) { liveFolders.hide(pullRequest, in: folder.id, for: duration) }
                    }
                }
            }
        }
    }
}

/// The marks at the end of a row's second line, in GitHub's order: stack, review, checks.
struct PullRequestMarks: View {
    let pullRequest: GitHubPullRequest

    var body: some View {
        HStack(spacing: 6) {
            // Merged: only that, its checks and review being over.
            if pullRequest.isMerged {
                Text(LiveFolderWording.merged)
                    .foregroundStyle(GitHubColor.merged)
                    .accessibilityHidden(true)
            } else if let stack = pullRequest.stack {
                HStack(spacing: 2) {
                    Octicon.stack.image(size: 11)
                    Text(LiveFolderWording.stackText(stack)).monospacedDigit()
                }
                .foregroundStyle(.secondary)
                .help(LiveFolderWording.stackLabel(stack))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(LiveFolderWording.stackLabel(stack))
            }
            if let review = LiveFolderWording.reviewMark(pullRequest) {
                review.octicon.image(size: 12)
                    .foregroundStyle(review.color)
                    .help(review.label)
                    .accessibilityLabel(review.label)
            }
            if let checks = LiveFolderWording.checksMark(pullRequest) {
                checks.octicon.image(size: 12)
                    .foregroundStyle(checks.color)
                    .help(checks.label)
                    .accessibilityLabel(checks.label)
            }
        }
        .fixedSize()
    }
}
