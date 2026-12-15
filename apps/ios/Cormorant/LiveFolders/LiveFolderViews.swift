import CormorantBrowser
import CormorantCore
import CormorantLiveFolders
import SwiftUI
import UIKit

// MARK: - Live folders in the switcher
//
// A live folder is a pinned tile after the Space's other pins (only while GitHub's switch is on for
// it); tapping it opens a panel like a pinned folder's, its rows the pull requests GitHub has now. The
// words and marks are CormorantKit's `LiveFolderWording`, shared with the Mac.

/// GitHub's own colors for a pull request's marks, light and dark.
extension Color {
    static let pullRequestOpen = Color(light: 0x1A7F37, dark: 0x3FB950)
    static let pullRequestDraft = Color(light: 0x59636E, dark: 0x8B949E)
    static let pullRequestMerged = Color(light: 0x8250DF, dark: 0xA371F7)
    static let checksPassed = Color(light: 0x1A7F37, dark: 0x3FB950)
    static let checksRunning = Color(light: 0x9A6700, dark: 0xD29922)
    static let checksFailed = Color(light: 0xD1242F, dark: 0xF85149)

    init(light: UInt32, dark: UInt32) {
        func color(_ hex: UInt32) -> UIColor {
            UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? color(dark) : color(light) })
    }
}

extension LiveFolderWording.ReviewMark {
    var image: ImageResource {
        switch self {
        case .waitingOnMe: .octiconEye
        case .changesRequested: .octiconFileDiff
        case .approved: .octiconApproved
        }
    }

    var color: Color {
        switch self {
        case .waitingOnMe: .primary
        case .changesRequested: .checksFailed
        case .approved: .checksPassed
        }
    }
}

extension LiveFolderWording.ChecksMark {
    var image: ImageResource {
        switch self {
        case .passed: .octiconCheck
        case .running: .octiconDot
        case .failed: .octiconX
        case .merged: .octiconMerged
        }
    }

    var color: Color {
        switch self {
        case .passed: .checksPassed
        case .running: .checksRunning
        case .failed: .checksFailed
        case .merged: .pullRequestMerged
        }
    }
}

/// An octicon at a size, in a color, with what VoiceOver (and a pointer's tooltip) says of it.
struct OcticonMark: View {
    let image: ImageResource
    var size: CGFloat = 13
    var color: Color = .secondary
    let label: String

    var body: some View {
        Image(image)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(color)
            .accessibilityLabel(label)
            .help(label)
    }
}

/// A live folder's glyph: the Mac's folder in the Space's color with the source's mark (or the icon
/// chosen for it in Settings) on its face, which tips back with it as it opens (`FolderDrawing`).
struct LiveFolderGlyph: View {
    let icon: String?
    let accent: Color
    /// About the point size an SF Symbol folder this size would have: the drawing is 1.25 times as wide.
    let size: CGFloat
    var isOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let width = size * 1.25
        FolderDrawing(isOpen: isOpen, tint: accent, width: width) {
            Group {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: width * 0.39, weight: .bold))
                } else {
                    Image(.octiconMarkGitHub)
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: width * 0.44, height: width * 0.44)
                }
            }
            .foregroundStyle(.white)
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: isOpen)
    }
}

/// The live folder's tile in the switcher's pin row, after the other pins: as a pinned folder's
/// tile, with the live folder's glyph. No badge; an old list shows its age in the panel only (the
/// tile's name already fills its width).
struct LiveFolderTile: View {
    let folder: LiveFolder
    let accent: Color
    /// Its contents are showing (the new tab panel's grid): the folder opens and the tile is ringed.
    var isOpen = false
    @ScaledMetric(relativeTo: .caption) private var scaledSide: CGFloat = 60

    private var side: CGFloat { min(scaledSide, 84) }
    private var radius: CGFloat { side * 0.28 }

    var body: some View {
        VStack(spacing: 6) {
            LiveFolderGlyph(icon: folder.icon, accent: accent, size: side * 0.42, isOpen: isOpen)
                .frame(width: side, height: side)
                .background {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(Color(.secondarySystemGroupedBackground))
                        .overlay {
                            RoundedRectangle(cornerRadius: radius, style: .continuous).fill(accent.opacity(0.14))
                        }
                }
                .shadow(color: .black.opacity(0.08), radius: 4, y: 1)
                .overlay {
                    if isOpen {
                        RoundedRectangle(cornerRadius: radius + 4, style: .continuous)
                            .strokeBorder(accent, lineWidth: 2.5)
                            .padding(-4)
                    }
                }
            Text(folder.name)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: side + 10)
        }
        .contentShape(.rect)
    }
}

/// A live folder's menu, on its tile (long press) and its panel's ⋯: when it last updated (and why it
/// couldn't since), Refresh, Live Folder Settings. Nothing else: the rest is in Settings.
struct LiveFolderMenu: View {
    @Environment(LiveFolders.self) private var liveFolders
    @Environment(BrowserStore.self) private var store
    let folder: LiveFolder
    /// The tile's menu says when it updated; the panel has that under its title.
    let showsStatus: Bool
    let onSettings: () -> Void

    var body: some View {
        if showsStatus {
            Section {
                Button(LiveFolderWording.status(liveFolders.status(folder.id),
                                                isRefreshing: liveFolders.refreshing.contains(folder.id), now: .now)) {}
                    .disabled(true)
            }
        }
        if let url = LiveFolderWording.singleSignOnURL(liveFolders.status(folder.id)) {
            Button("Authorize Single Sign-On", systemImage: "person.badge.key") {
                LiveFolderOpening.openGitHubPage(url, store: store)
            }
        }
        Button("Refresh", systemImage: "arrow.clockwise") {
            Task { await liveFolders.refresh(folder.id, force: true) }
        }
        Button("Live Folder Settings", systemImage: "gearshape", action: onSettings)
    }
}

/// A live folder opened from its tile, like a pinned folder's panel: its name, when it last updated
/// (or why it couldn't), ⋯ and ✕, over its pull requests as rows. Signed out, it offers Sign In. While
/// it's open the list refreshes when it's over a minute old, and every minute (`LiveFolders`).
struct LiveFolderPanel: View {
    @Environment(LiveFolders.self) private var liveFolders
    let folder: LiveFolder
    let accent: Color
    /// A row tapped: as "Open in the GitHub app" says.
    let onOpen: (GitHubPullRequest) -> Void
    /// A row's Open in Tab (or Open in GitHub App, with the app not there).
    let onOpenInTab: (GitHubPullRequest) -> Void
    /// A stack's header tapped: its page on GitHub, in a tab.
    let onOpenStack: (LiveFolderStack) -> Void
    let onSettings: () -> Void
    let onSignIn: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            content
        }
        .padding(.bottom, 8)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 30, style: .continuous))
        .shadow(color: .black.opacity(0.2), radius: 24, y: 10)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, onDismiss)
        .accessibilityIdentifier("LiveFolderPanel")
        .onAppear { liveFolders.setOnScreen(folder.id, true) }
        .onDisappear { liveFolders.setOnScreen(folder.id, false) }
    }

    private var header: some View {
        HStack(spacing: 10) {
            LiveFolderGlyph(icon: folder.icon, accent: accent, size: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.name)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                if liveFolders.isSignedIn {
                    // Kept current while the panel is up.
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        statusLine(now: context.date)
                    }
                }
            }
            Spacer(minLength: 0)
            Menu {
                LiveFolderMenu(folder: folder, showsStatus: false, onSettings: onSettings)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 36)
                    .background(Color(.tertiarySystemFill), in: .circle)
            }
            .tint(.primary)
            .accessibilityLabel("Live Folder Actions")
            .accessibilityIdentifier("LiveFolderPanelMenu")
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
                    .background(Color(.tertiarySystemFill), in: .circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            .accessibilityIdentifier("LiveFolderPanelClose")
        }
        .padding(.leading, 20)
        .padding(.trailing, 14)
        .padding(.top, 16)
        .padding(.bottom, 8)
    }

    /// "Updated 2 minutes ago", or why it couldn't refresh; the clock and age first once the list is
    /// over 15 minutes old.
    private func statusLine(now: Date) -> some View {
        let status = liveFolders.status(folder.id)
        let isOld = liveFolders.isOld(folder.id)
        return HStack(alignment: .firstTextBaseline, spacing: 4) {
            if isOld {
                OcticonMark(image: .octiconClock, size: 11, label: "Out of date")
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                if let age = LiveFolderWording.age(status.lastSuccessAt, now: now) {
                    Text(age)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .accessibilityHidden(true)
                }
            }
            Text(LiveFolderWording.status(status, isRefreshing: liveFolders.refreshing.contains(folder.id), now: now))
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("LiveFolderStatus")
    }

    @ViewBuilder
    private var content: some View {
        if !liveFolders.isSignedIn {
            signedOut
        } else {
            let rows = liveFolders.rows(folder)
            if rows.isEmpty {
                // None open: the folder is just open with nothing in it (its header says when it updated).
                let status = liveFolders.status(folder.id)
                if status.lastSuccessAt == nil && status.problem == nil { loading }
            } else {
                ViewThatFits(in: .vertical) {
                    list(rows)
                    ScrollView { list(rows) }
                        .scrollBounceBehavior(.basedOnSize)
                }
            }
        }
    }

    private func list(_ rows: [GitHubPullRequest]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(LiveFolderItem.items(rows).enumerated()), id: \.element.id) { index, item in
                if index > 0 { Divider().padding(.leading, 49) }
                switch item {
                case .pullRequest(let pullRequest):
                    PullRequestRow(pullRequest: pullRequest, folder: folder, onOpen: { onOpen(pullRequest) },
                                   onOpenInTab: { onOpenInTab(pullRequest) })
                case .stack(let stack):
                    StackGroup(stack: stack, folder: folder, onOpen: onOpen, onOpenInTab: onOpenInTab,
                               onOpenStack: { onOpenStack(stack) })
                }
            }
        }
    }

    /// The first refresh, under way.
    private var loading: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text("Asking GitHub")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    private var signedOut: some View {
        VStack(spacing: 14) {
            Image(.octiconMarkGitHub)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 34, height: 34)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Sign in to GitHub to see your pull requests here.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Sign In", action: onSignIn)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("LiveFolderSignIn")
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 24)
    }
}

/// A pull request as a row: the PR octicon (grey for a draft), its title, then "owner/repo #n" and its
/// marks: place in a stack, review state, checks. The title is a stranger's text: never Markdown. In a
/// stack's group (`inStack`), its title is less the prefix the group's name says, its second line its
/// number and branch, and its icon a point on the stack's rail.
struct PullRequestRow: View {
    @Environment(BrowserStore.self) private var store
    let pullRequest: GitHubPullRequest
    let folder: LiveFolder
    let onOpen: () -> Void
    let onOpenInTab: () -> Void
    var inStack: (title: String, branch: String?)?

    /// The row's own tab is the one in front, whatever page of the pull request it's on.
    private var isShown: Bool {
        guard let tab = store.activeTab else { return false }
        return tab.liveFolderID == folder.id && tab.liveFolderItemID == pullRequest.id
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(alignment: .top, spacing: 12) {
                OcticonMark(image: pullRequest.isMerged ? .octiconMerged
                                : pullRequest.isDraft ? .octiconPullRequestDraft : .octiconPullRequest, size: 17,
                            color: pullRequest.isMerged ? .pullRequestMerged
                                : pullRequest.isDraft ? .pullRequestDraft : .pullRequestOpen,
                            label: LiveFolderWording.kindLabel(pullRequest))
                    .stackRailPoint(inStack == nil ? nil : pullRequest.isMerged ? .merged : .open, id: pullRequest.id)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: inStack?.title ?? pullRequest.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(pullRequest.isDraft || pullRequest.isMerged ? .secondary : .primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: 8) {
                        Text(verbatim: inStack.map { LiveFolderWording.stackMemberSubtitle(pullRequest, branch: $0.branch) }
                            ?? LiveFolderWording.subtitle(pullRequest))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        marks
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(isShown ? Color.primary.opacity(0.08) : .clear, in: .rect(cornerRadius: 14))
            .padding(.horizontal, 6)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu { PullRequestMenu(pullRequest: pullRequest, folder: folder, onOpenInTab: onOpenInTab) }
        // The title first, then each mark's label in the order they show.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: pullRequest.title))
        .accessibilityValue(LiveFolderWording.accessibilityValue(pullRequest))
        .accessibilityAddTraits(isShown ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("LiveFolderRow")
    }

    @ViewBuilder
    private var marks: some View {
        // Merged: only that, its checks and review being over.
        if pullRequest.isMerged {
            Text(LiveFolderWording.merged)
                .foregroundStyle(Color.pullRequestMerged)
                .fixedSize()
                .accessibilityHidden(true)
        } else {
            openMarks
        }
    }

    @ViewBuilder
    private var openMarks: some View {
        // In a group, its place is the rail's to say.
        if inStack == nil, let stack = pullRequest.stack {
            HStack(spacing: 3) {
                OcticonMark(image: .octiconStack, size: 12, label: "Stack")
                Text(LiveFolderWording.stackText(stack))
                    .monospacedDigit()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(LiveFolderWording.stackLabel(stack))
            .help(LiveFolderWording.stackLabel(stack))
        }
        if let review = LiveFolderWording.reviewMark(pullRequest) {
            OcticonMark(image: review.image, size: 13, color: review.color, label: review.label)
        }
        if let checks = LiveFolderWording.checksMark(pullRequest) {
            OcticonMark(image: checks.image, size: checks == .running ? 11 : 13, color: checks.color, label: checks.label)
        }
    }
}

/// A pull request row's long-press menu: Copy Link, Copy Reference, Share, Hide from Folder, and
/// whichever of Open in Tab and Open in GitHub App a tap doesn't do. No ellipses.
struct PullRequestMenu: View {
    @Environment(BrowserStore.self) private var store
    @Environment(LiveFolders.self) private var liveFolders
    let pullRequest: GitHubPullRequest
    let folder: LiveFolder
    let onOpenInTab: () -> Void

    var body: some View {
        if pullRequest.hasGitHubURL {
            Section {
                if LiveFolderOpening.opensInGitHubApp(folder, store: store) {
                    Button("Open in Tab", systemImage: "plus.square.on.square", action: onOpenInTab)
                } else {
                    Button("Open in GitHub App", systemImage: "arrow.up.forward.app") {
                        LiveFolderOpening.openInGitHubApp(pullRequest, otherwise: onOpenInTab)
                    }
                }
            }
            Section {
                Button("Copy Link", systemImage: "link") {
                    UIPasteboard.general.url = TrackingParameters.removed(from: pullRequest.url)
                }
                Button("Copy Reference", systemImage: "number") {
                    UIPasteboard.general.string = LiveFolderWording.reference(pullRequest)
                }
                ShareLink(item: TrackingParameters.removed(from: pullRequest.url)) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
            }
        }
        Menu {
            ForEach(HideDuration.allCases, id: \.self) { duration in
                Button(duration.title) {
                    withAnimation(.snappy(duration: 0.25)) { liveFolders.hide(pullRequest, in: folder.id, for: duration) }
                }
            }
        } label: {
            Label("Hide from Folder", systemImage: "eye.slash")
        }
        // Its tab, shown as this row rather than as a card: closed from here.
        if let tab = store.state.liveFolderTab(folder.id, item: pullRequest.id) {
            Section {
                Button("Close Tab", systemImage: "xmark", role: .destructive) { store.close(tab.id) }
            }
        }
    }
}

/// Opening a live folder's row: in GitHub's app when "Open in the GitHub app" is on and it's
/// installed, else in a tab in the folder's Space (the one already on it, if there is one).
@MainActor
enum LiveFolderOpening {
    static func opensInGitHubApp(_ folder: LiveFolder, store: BrowserStore) -> Bool {
        store.resolved(Settings.opensPullRequestsInGitHubApp, inSpace: folder.spaceID).value
    }

    /// What a tap does: `inTab` opens it in a tab (and closes the switcher).
    static func open(_ pullRequest: GitHubPullRequest, folder: LiveFolder, store: BrowserStore,
                     inTab: @escaping () -> Void) {
        guard pullRequest.hasGitHubURL else { return }
        if opensInGitHubApp(folder, store: store) {
            openInGitHubApp(pullRequest, otherwise: inTab)
        } else {
            inTab()
        }
    }

    /// Opens the pull request in GitHub's app; `otherwise` when it isn't installed (or the link
    /// isn't one it takes).
    static func openInGitHubApp(_ pullRequest: GitHubPullRequest, otherwise: @escaping () -> Void) {
        guard pullRequest.hasGitHubURL else { return }
        UIApplication.shared.open(pullRequest.url, options: [.universalLinksOnly: true]) { opened in
            if !opened { otherwise() }
        }
    }

    @discardableResult
    static func openInTab(_ pullRequest: GitHubPullRequest, folder: LiveFolder, store: BrowserStore) -> Bool {
        guard pullRequest.hasGitHubURL else { return false }
        return store.openLiveFolderItem(pullRequest.url, item: pullRequest.id, inLiveFolder: folder.id) != nil
    }

    /// GitHub's page for a stack, in the tab the live folder keeps for it.
    static func openInTab(_ stack: LiveFolderStack, folder: LiveFolder, store: BrowserStore) -> Bool {
        guard let url = stack.url else { return false }
        return store.openLiveFolderItem(url, item: stack.id, inLiveFolder: folder.id) != nil
    }

    /// A github.com page (sign-in, the app's installations, its authorizations) in a tab in the live
    /// folder's Space, where GitHub's cookies are, with Settings and the switcher closed over it.
    static func openGitHubPage(_ url: URL, store: BrowserStore) {
        var spaceID = store.state.gitHubLiveFolder?.spaceID ?? store.state.activeSpaceID
        if spaceID == Space.incognitoID { spaceID = Space.defaultID }
        guard store.openLink(url, inBackground: false, inSpace: spaceID, from: nil, handoff: nil) != nil else { return }
        store.closeSheetsRequest += 1
    }
}

// MARK: - Stacks

/// A stack two or more of whose pull requests are in the folder: its header, then (open) its pull
/// requests, top of the stack first, down to the branch it's built on, a rail through their icons and
/// no dividers between them. Open or closed is this device's alone.
struct StackGroup: View {
    let stack: LiveFolderStack
    let folder: LiveFolder
    let onOpen: (GitHubPullRequest) -> Void
    let onOpenInTab: (GitHubPullRequest) -> Void
    let onOpenStack: () -> Void
    @AppStorage private var storedClosed: Bool
    /// What's drawn, changed inside the animation (a defaults write can land outside it), and kept
    /// in step with the stored value (the other copy `ViewThatFits` keeps, the other panel).
    @State private var shownClosed: Bool?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(BrowserStore.self) private var store

    init(stack: LiveFolderStack, folder: LiveFolder, onOpen: @escaping (GitHubPullRequest) -> Void,
         onOpenInTab: @escaping (GitHubPullRequest) -> Void, onOpenStack: @escaping () -> Void) {
        self.stack = stack
        self.folder = folder
        self.onOpen = onOpen
        self.onOpenInTab = onOpenInTab
        self.onOpenStack = onOpenStack
        _storedClosed = AppStorage(wrappedValue: false, stack.closedKey(folderID: folder.id))
    }

    private var isClosed: Bool { shownClosed ?? storedClosed }

    /// The tab in front is the stack's page or one of its pull requests': the group sits in a well.
    private var isFocused: Bool {
        guard let tab = store.activeTab, tab.liveFolderID == folder.id, let item = tab.liveFolderItemID else { return false }
        return item == stack.id || stack.pullRequests.contains { $0.id == item }
    }

    private var motion: Animation { reduceMotion ? .easeOut(duration: 0.2) : .snappy(duration: 0.28) }

    var body: some View {
        VStack(spacing: 0) {
            StackHeader(stack: stack, folder: folder, isOpen: !isClosed, onOpen: onOpenStack, toggle: toggle)
            // Its pull requests slide in from under the header and back, clipped to their own place.
            VStack(spacing: 0) {
                if !isClosed {
                    VStack(spacing: 0) {
                        ForEach(stack.entries) { entry in
                            switch entry {
                            case .pullRequest(let pullRequest, let title, let branch):
                                PullRequestRow(pullRequest: pullRequest, folder: folder, onOpen: { onOpen(pullRequest) },
                                               onOpenInTab: { onOpenInTab(pullRequest) }, inStack: (title, branch))
                            case .missing(let number):
                                StackFootnote(text: LiveFolderWording.stackMissing(number), point: .missing)
                            }
                        }
                        if let base = stack.base { StackFootnote(text: base, point: .base) }
                    }
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                }
            }
            .clipped()
        }
        .background {
            RoundedRectangle(cornerRadius: 16)
                .fill(Color.primary.opacity(0.05))
                .padding(.horizontal, 6)
                .opacity(isFocused ? 1 : 0)
                .animation(.easeOut(duration: 0.18), value: isFocused)
        }
        .overlayPreferenceValue(StackRailPoints.self) { points in
            GeometryReader { proxy in
                StackRail(points: points.map { ($0.id, $0.kind, proxy[$0.bounds]) }, isOpen: !isClosed)
            }
            .allowsHitTesting(false)
        }
        .onChange(of: storedClosed) { _, closed in
            if shownClosed != closed { withAnimation(motion) { shownClosed = closed } }
        }
    }

    private func toggle() {
        let closed = !isClosed
        withAnimation(motion) { shownClosed = closed }
        storedClosed = closed
    }
}

/// The stack's name and a chevron, over "Stack #659 in owner/repo" and its count and worst check. A
/// tap opens or closes the group, as a folder does; the button at the end of the name opens GitHub's
/// page for the stack in a tab.
private struct StackHeader: View {
    @Environment(BrowserStore.self) private var store
    let stack: LiveFolderStack
    let folder: LiveFolder
    let isOpen: Bool
    let onOpen: () -> Void
    let toggle: () -> Void

    /// Its page's tab is in front, or (closed) one of its pull requests' is.
    private var isShown: Bool {
        guard let tab = store.activeTab, tab.liveFolderID == folder.id, let item = tab.liveFolderItemID else { return false }
        return item == stack.id || (!isOpen && stack.pullRequests.contains { $0.id == item })
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            OcticonMark(image: .octiconStack, size: 17, label: "Stack")
                .stackRailPoint(.header, id: "header")
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(verbatim: stack.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .frame(width: 20)
                    Spacer(minLength: 8)
                    if stack.url != nil {
                        Button(action: onOpen) {
                            Image(systemName: "arrow.up.right.square")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(width: 32, height: 20, alignment: .trailing)
                                // A target 44 wide and tall, out over the empty line before it.
                                .padding(.leading, 12)
                                .padding(.vertical, 12)
                                .contentShape(.rect)
                                .padding(.leading, -12)
                                .padding(.vertical, -12)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Open Stack Page")
                        .accessibilityIdentifier("LiveFolderStackPage")
                    }
                }
                HStack(spacing: 8) {
                    Text(verbatim: LiveFolderWording.stackSubtitle(stack))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(LiveFolderWording.stackCount(stack))
                        .monospacedDigit()
                        .fixedSize()
                    if stack.isWaitingOnMyReview {
                        let review = LiveFolderWording.ReviewMark.waitingOnMe
                        OcticonMark(image: review.image, size: 13, color: review.color, label: review.label)
                    }
                    if let checks = stack.checks {
                        OcticonMark(image: checks.image, size: checks == .running ? 11 : 13, color: checks.color, label: checks.label)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(isShown ? Color.primary.opacity(0.08) : .clear, in: .rect(cornerRadius: 14))
        .padding(.horizontal, 6)
        .contentShape(.rect)
        .onTapGesture(perform: toggle)
        .contextMenu {
            if stack.url != nil {
                Button("Open Stack Page", systemImage: "arrow.up.right.square", action: onOpen)
            }
            Button(isOpen ? "Close Stack" : "Open Stack", systemImage: isOpen ? "chevron.up" : "chevron.down", action: toggle)
            if let url = stack.url {
                Section {
                    Button("Copy Link", systemImage: "link") {
                        UIPasteboard.general.url = TrackingParameters.removed(from: url)
                    }
                    ShareLink(item: TrackingParameters.removed(from: url)) { Label("Share", systemImage: "square.and.arrow.up") }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: stack.name))
        .accessibilityValue(LiveFolderWording.stackAccessibilityValue(stack) + (isOpen ? ", Expanded" : ", Collapsed"))
        .accessibilityAddTraits(isShown ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, toggle)
        .accessibilityAction(named: "Open Stack Page", onOpen)
        .accessibilityIdentifier("LiveFolderStack")
    }
}

/// A short line under the titles with a ring on the rail: a pull request of the stack's the folder
/// doesn't show, or the branch the stack is built on.
private struct StackFootnote: View {
    let text: String
    let point: StackRailPoint.Kind

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .strokeBorder(.tertiary, lineWidth: 1.5)
                .frame(width: 7, height: 7)
                .stackRailPoint(point, id: text)
                .frame(width: 17)
            Text(verbatim: text)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.top, 2)
        .padding(.bottom, 10)
        .accessibilityElement(children: .combine)
    }
}

/// A point on a stack's rail, and where it is.
struct StackRailPoint {
    enum Kind { case header, open, merged, missing, base }
    /// Which row it is, so the lines to and from it fade in and out with it and move with it.
    let id: String
    let kind: Kind
    let bounds: Anchor<CGRect>
}

struct StackRailPoints: PreferenceKey {
    static let defaultValue: [StackRailPoint] = []
    static func reduce(value: inout [StackRailPoint], nextValue: () -> [StackRailPoint]) { value += nextValue() }
}

extension View {
    /// Marks this view as a point on its stack's rail (nil: not in a stack).
    @ViewBuilder func stackRailPoint(_ kind: StackRailPoint.Kind?, id: String) -> some View {
        if let kind {
            anchorPreference(key: StackRailPoints.self, value: .bounds) { [StackRailPoint(id: id, kind: kind, bounds: $0)] }
        } else {
            self
        }
    }
}

/// The line down a stack's icons, from its header to the branch it's built on, stopping short of each:
/// purple below a merged pull request (for the hour it stays), dashed to or from one the folder doesn't
/// show. A view per line rather than one drawing, so a line moves with the rows it joins and fades in
/// and out with them as the group opens and closes.
private struct StackRail: View {
    let points: [(id: String, kind: StackRailPoint.Kind, frame: CGRect)]
    /// Closing, the lines under the header fade as the rows slide up under it (and opening, back in),
    /// rather than sliding over it.
    let isOpen: Bool

    private struct Segment: Identifiable {
        let id: String
        let x: CGFloat, top: CGFloat, length: CGFloat
        let color: Color
        let dashed: Bool
    }

    private var segments: [Segment] {
        zip(points, points.dropFirst()).compactMap { a, b in
            let top = a.frame.maxY + 4, bottom = b.frame.minY - 4
            guard bottom > top else { return nil }
            return Segment(id: "\(a.id)>\(b.id)", x: a.frame.midX, top: top, length: bottom - top,
                           color: a.kind == .merged ? .pullRequestMerged : .secondary.opacity(0.45),
                           dashed: a.kind == .missing || b.kind == .missing)
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(segments) { segment in
                RailLine()
                    .stroke(segment.color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: segment.dashed ? [2, 3] : []))
                    .frame(width: 2, height: segment.length)
                    .offset(x: segment.x - 1, y: segment.top)
                    .opacity(isOpen || segment.id.hasPrefix("header>") ? 1 : 0)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// A vertical line down the middle of its frame.
private nonisolated struct RailLine: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        }
    }
}
