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
            ForEach(liveFolders.items(folder)) { item in
                switch item {
                case .pullRequest(let pullRequest):
                    PullRequestRow(pullRequest: pullRequest, folder: folder, context: context)
                case .stack(let stack):
                    StackGroup(stack: stack, folder: folder, context: context)
                }
            }
            // None open once GitHub has answered: the folder is just open with nothing under it.
            if rows.isEmpty, status.lastSuccessAt == nil {
                let note = liveFolders.refreshing.contains(folder.id) ? "Loading"
                    : status.problem.map { $0.explanation() } ?? "Loading"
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
/// A click opens it in a tab in the folder's Space, or goes to the tab already on it. In a stack's
/// group (`inStack`), its title is less the prefix the group's name says, its second line its number
/// and branch, and its icon a point on the stack's rail.
private struct PullRequestRow: View {
    let pullRequest: GitHubPullRequest
    let folder: LiveFolder
    let context: SidebarContext
    var inStack: (title: String, branch: String?)?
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
                .stackRailPoint(inStack == nil ? nil : pullRequest.isMerged ? .merged : .open, id: pullRequest.id)
            VStack(alignment: .leading, spacing: 0) {
                // Written by whoever opened the pull request: never read as Markdown.
                Text(verbatim: inStack?.title ?? pullRequest.title)
                    .lineLimit(1)
                    .foregroundStyle(pullRequest.isDraft || pullRequest.isMerged ? .secondary : .primary)
                    .fontWeight(isShown ? .medium : .regular)
                HStack(spacing: 6) {
                    Text(verbatim: inStack.map { LiveFolderWording.stackMemberSubtitle(pullRequest, branch: $0.branch) }
                        ?? LiveFolderWording.subtitle(pullRequest))
                        .lineLimit(1)
                        .foregroundStyle(.tertiary)
                    Spacer(minLength: 2)
                    // In a group, its place is the rail's to say.
                    PullRequestMarks(pullRequest: pullRequest, showsStack: inStack == nil)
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
        .help(inStack == nil ? "" : pullRequest.title)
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
    var showsStack = true

    var body: some View {
        HStack(spacing: 6) {
            // Merged: only that, its checks and review being over.
            if pullRequest.isMerged {
                Text(LiveFolderWording.merged)
                    .foregroundStyle(GitHubColor.merged)
                    .accessibilityHidden(true)
            } else if showsStack, let stack = pullRequest.stack {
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

// MARK: - Stacks

/// A stack two or more of whose pull requests are in the folder: its header, then (open) its pull
/// requests, top of the stack first, down to the branch it's built on, a rail through their icons.
/// Open or closed is this Mac's alone.
private struct StackGroup: View {
    let stack: LiveFolderStack
    let folder: LiveFolder
    let context: SidebarContext
    @AppStorage private var storedClosed: Bool
    /// What's drawn, changed inside the animation (a defaults write can land outside it), and kept
    /// in step with the stored value.
    @State private var shownClosed: Bool?
    @Environment(\.sidebarRow) private var row
    @Environment(\.colorScheme) private var colorScheme

    init(stack: LiveFolderStack, folder: LiveFolder, context: SidebarContext) {
        self.stack = stack
        self.folder = folder
        self.context = context
        _storedClosed = AppStorage(wrappedValue: false, stack.closedKey(folderID: folder.id))
    }

    private var isClosed: Bool { shownClosed ?? storedClosed }

    /// The tab in front is the stack's page or one of its pull requests': the group sits in a well.
    private var isFocused: Bool {
        guard let tab = context.shownTabID.flatMap({ context.store.state.tab($0) }), tab.liveFolderID == folder.id,
              let item = tab.liveFolderItemID else { return false }
        return item == stack.id || stack.pullRequests.contains { $0.id == item }
    }

    var body: some View {
        VStack(spacing: 2) {
            StackHeader(stack: stack, folder: folder, context: context, isOpen: !isClosed, toggle: toggle)
            // Its pull requests slide in from under the header and back, clipped to their own place.
            VStack(spacing: 0) {
                if !isClosed {
                VStack(spacing: 2) {
                    ForEach(stack.entries) { entry in
                        switch entry {
                        case .pullRequest(let pullRequest, let title, let branch):
                            PullRequestRow(pullRequest: pullRequest, folder: folder, context: context, inStack: (title, branch))
                        case .missing(let number):
                            StackFootnote(text: LiveFolderWording.stackMissing(number), point: .missing,
                                          url: URL(string: "https://github.com/\(stack.repository)/pull/\(number)"),
                                          folder: folder, context: context)
                        }
                    }
                    if let base = stack.base {
                        StackFootnote(text: base, point: .base, url: nil, folder: folder, context: context)
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .clipped()
        }
        .background {
            RoundedRectangle(cornerRadius: 10)
                .fill(colorScheme == .dark ? Color.white.opacity(0.045) : .black.opacity(0.04))
                .padding(.leading, row.indent)
                .opacity(isFocused ? 1 : 0)
                .animation(.easeOut(duration: 0.18), value: isFocused)
        }
        .overlayPreferenceValue(StackRailPoints.self) { points in
            GeometryReader { proxy in
                StackRail(points: points.map { ($0.id, $0.kind, proxy[$0.bounds]) }, isOpen: !isClosed, gap: 3)
            }
            .allowsHitTesting(false)
        }
        .onChange(of: storedClosed) { _, closed in
            if shownClosed != closed { withAnimation(Self.motion) { shownClosed = closed } }
        }
    }

    static let motion = Animation.snappy(duration: 0.24)

    private func toggle() {
        let closed = !isClosed
        withAnimation(Self.motion) { shownClosed = closed }
        storedClosed = closed
    }
}

/// The stack's name over "Stack #659 in owner/repo", its count and worst check at the end. A click
/// opens or closes the group, as a folder's row does (the glyph turns into a chevron on hover); the
/// button that shows on hover at the end of the name opens GitHub's page for the stack, in the
/// header's own tab (lit while it's in front).
private struct StackHeader: View {
    let stack: LiveFolderStack
    let folder: LiveFolder
    let context: SidebarContext
    let isOpen: Bool
    let toggle: () -> Void
    @State private var hovering = false
    @Environment(\.sidebarRow) private var row

    var body: some View {
        let shownTab = context.shownTabID.flatMap { context.store.state.tab($0) }
        // Its page's tab is in front, or (closed) one of its pull requests' is.
        let isShown = shownTab?.liveFolderID == folder.id && shownTab?.liveFolderItemID.map { item in
            item == stack.id || (!isOpen && stack.pullRequests.contains { $0.id == item })
        } == true
        HStack(alignment: .firstTextBaseline, spacing: row.spacing) {
            ZStack {
                if hovering {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .foregroundStyle(.primary)
                } else {
                    Octicon.stack.image(size: 14).foregroundStyle(.secondary)
                }
            }
            .frame(width: 14, height: 14)
            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2.5 }
            .frame(width: row.folderWidth)
            .stackRailPoint(.header, id: "header")
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Text(verbatim: stack.name)
                        .lineLimit(1)
                        .fontWeight(row.folderWeight)
                    Spacer(minLength: 2)
                    if stack.url != nil {
                        Button(action: openPage) {
                            Image(systemName: "arrow.up.right.square")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .frame(width: 18, height: 14)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .help("Open Stack Page on GitHub")
                        .opacity(hovering ? 1 : 0)
                        .allowsHitTesting(hovering)
                        .accessibilityHidden(true)
                    }
                }
                HStack(spacing: 6) {
                    Text(verbatim: LiveFolderWording.stackSubtitle(stack))
                        .lineLimit(1)
                        .foregroundStyle(.tertiary)
                    Spacer(minLength: 2)
                    StackMarks(stack: stack)
                }
                .font(.system(size: row.subtitleSize))
            }
        }
        .rowStyle(isActive: isShown, hovering: hovering)
        .padding(.leading, row.indent)
        .onHover { hovering = $0 }
        .onTapGesture(perform: toggle)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: stack.name))
        .accessibilityValue(LiveFolderWording.stackAccessibilityValue(stack) + (isOpen ? ", Expanded" : ", Collapsed"))
        .accessibilityAddTraits(isShown ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, toggle)
        .accessibilityAction(named: "Open Stack Page", openPage)
        .contextMenu {
            Button("Open Stack Page", action: openPage).disabled(stack.url == nil)
            Button(isOpen ? "Close Stack" : "Open Stack", action: toggle)
            if let url = stack.url {
                Button("Copy Link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([url as NSURL])
                }
                ShareLink(item: url) { Text("Share") }
            }
        }
    }

    private func openPage() {
        guard let url = stack.url else { return }
        context.store.openLiveFolderItem(url, item: stack.id, inLiveFolder: folder.id)
    }
}

/// The header's marks: how many are open (or merged), waiting on your review, the worst check.
struct StackMarks: View {
    let stack: LiveFolderStack

    var body: some View {
        HStack(spacing: 6) {
            Text(LiveFolderWording.stackCount(stack))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            if stack.isWaitingOnMyReview {
                let review = LiveFolderWording.ReviewMark.waitingOnMe
                review.octicon.image(size: 12)
                    .foregroundStyle(review.color)
                    .help(review.label)
            }
            if let checks = stack.checks {
                checks.octicon.image(size: 12)
                    .foregroundStyle(checks.color)
                    .help(checks.label)
            }
        }
        .fixedSize()
    }
}

/// A short line under the titles' column with a ring on the rail: a pull request of the stack's the
/// folder doesn't show (a click opens it), or the branch the stack is built on.
private struct StackFootnote: View {
    let text: String
    let point: StackRailPoint.Kind
    let url: URL?
    let folder: LiveFolder
    let context: SidebarContext
    @State private var hovering = false
    @Environment(\.sidebarRow) private var row

    var body: some View {
        HStack(spacing: row.spacing) {
            Circle()
                .strokeBorder(.tertiary, lineWidth: 1.5)
                .frame(width: 7, height: 7)
                .stackRailPoint(point, id: text)
                .frame(width: row.folderWidth)
            Text(verbatim: text)
                .lineLimit(1)
                .font(.system(size: row.subtitleSize))
                .foregroundStyle(hovering && url != nil ? .secondary : .tertiary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, SidebarRow.padding)
        .frame(height: 20)
        .contentShape(.rect)
        .padding(.leading, row.indent)
        .onHover { hovering = $0 }
        .onTapGesture {
            guard let url else { return }
            context.store.openLiveFolderRow(url, inSpace: folder.spaceID)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(url == nil ? [] : .isButton)
        .accessibilityAction {
            guard let url else { return }
            context.store.openLiveFolderRow(url, inSpace: folder.spaceID)
        }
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

/// The line down a stack's icons, from its header to the branch it's built on, stopping `gap` short
/// of each: purple below a merged pull request (for the hour it stays), dashed to or from one the
/// folder doesn't show. A view per line rather than one drawing, so a line moves with the rows it
/// joins and fades in and out with them as the group opens and closes.
private struct StackRail: View {
    let points: [(id: String, kind: StackRailPoint.Kind, frame: CGRect)]
    /// Closing, the lines under the header fade as the rows slide up under it (and opening, back in),
    /// rather than sliding over it.
    let isOpen: Bool
    let gap: CGFloat

    private struct Segment: Identifiable {
        let id: String
        let x: CGFloat, top: CGFloat, length: CGFloat
        let color: Color
        let dashed: Bool
    }

    private var segments: [Segment] {
        zip(points, points.dropFirst()).compactMap { a, b in
            let top = a.frame.maxY + gap, bottom = b.frame.minY - gap
            guard bottom > top else { return nil }
            return Segment(id: "\(a.id)>\(b.id)", x: a.frame.midX, top: top, length: bottom - top,
                           color: a.kind == .merged ? GitHubColor.merged : .secondary.opacity(0.45),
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
