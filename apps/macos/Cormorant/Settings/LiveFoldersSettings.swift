import AppKit
import CormorantBrowser
import CormorantCore
import CormorantLiveFolders
import SwiftUI

/// Settings › Live Folders: "Settings for", then one group per source (GitHub's, for now), its
/// switch and account, then its folder's settings. "Settings for" picks the level a setting is
/// changed at (everywhere, this Mac, a profile, a Space), back to Everywhere each time the page opens.
/// A setting set at that level has a cyan edge and a Reset to the level below; one that can't be set
/// there is dimmed. The folder's own rows belong to the folder, which is the same everywhere: they're
/// dimmed at any other level.
struct LiveFoldersSettings: View {
    let store: BrowserStore
    @State private var level: SettingLevel = .everywhere
    @Environment(LiveFolders.self) private var liveFolders

    var body: some View {
        Form {
            // The page's first row, as every other page starts: a header of its own would start this
            // page lower than the rest.
            Section {
                LevelPicker(store: store, level: $level)
            } footer: {
                Text("Picks what you're changing: everywhere, this Mac, a profile or a Space. Reset goes back to the level below.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                GitHubSwitchRow(store: store, level: level)
                StackNamesRow(store: store, level: level)
                AccountRow(store: store)
                if let folder = store.state.gitHubLiveFolder {
                    GitHubFolderRows(store: store, folder: folder)
                        .disabled(level != .everywhere)
                        .opacity(level == .everywhere ? 1 : 0.45)
                } else {
                    AddFolderRow(store: store)
                }
            } header: {
                Text("GitHub")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            level = .everywhere
            guard liveFolders.isSignedIn else { return }
            Task {
                // Where the app is installed now: an account or organization added since gets its count.
                let before = liveFolders.installations
                await liveFolders.refreshInstallations()
                if liveFolders.installations != before, let folder = store.state.gitHubLiveFolder {
                    await liveFolders.refresh(folder.id, force: true)
                }
            }
        }
    }
}

/// Everywhere, This Mac, then the profiles, then the Spaces.
private struct LevelPicker: View {
    let store: BrowserStore
    @Binding var level: SettingLevel

    var body: some View {
        Picker("Settings for", selection: $level) {
            Text("Everywhere").tag(SettingLevel.everywhere)
            Text("This Mac").tag(SettingLevel.device)
            Divider()
            ForEach(store.state.profiles) { profile in
                Label { Text(profile.name) } icon: { Image(nsImage: ProfileMonogram.menuImage(for: profile)) }
                    .tag(SettingLevel.profile(profile.id))
            }
            Divider()
            ForEach(store.state.switchableSpaces.filter { $0.id != Space.incognitoID }) { space in
                Label { Text(space.name.isEmpty ? "Untitled Space" : space.name) } icon: {
                    Image(nsImage: SpaceBadge.menuImage(for: space))
                }
                .tag(SettingLevel.space(space.id))
            }
        }
    }
}

/// A setting set at the level being shown: the brand's cyan down its leading edge.
private struct SetHereEdge: ViewModifier {
    let isSetHere: Bool

    func body(content: Content) -> some View {
        content.overlay(alignment: .leading) {
            if isSetHere {
                Capsule()
                    .fill(Color.brandCyan)
                    .frame(width: 3)
                    .padding(.vertical, 2)
                    .offset(x: -10)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// GitHub's switch: whether its folder shows and refreshes, at the chosen level.
private struct GitHubSwitchRow: View {
    let store: BrowserStore
    let level: SettingLevel

    var body: some View {
        let key = Settings.gitHubLiveFolders
        let layers = store.state.settingLayers(at: level, device: store.settings.deviceSettings)
        let canSet = key.canBeSet(at: level)
        let isSetHere = layers.isSet(key, at: level)
        HStack(spacing: 11) {
            Octicon.markGitHub.image(size: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text("GitHub")
                Text("A folder of your open pull requests")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                LevelNote(store: store, level: level, isSetHere: isSetHere, canSet: canSet) {
                    store.set(key, to: nil, at: level)
                }
            }
            Spacer()
            Toggle("GitHub", isOn: Binding(get: { layers.resolve(key).value }, set: { store.set(key, to: $0, at: level) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(!canSet)
        }
        .opacity(canSet ? 1 : 0.45)
        .modifier(SetHereEdge(isSetHere: isSetHere))
    }
}

/// What a stack's header says: Apple Intelligence's name, the rules' from its titles, or its number.
private struct StackNamesRow: View {
    let store: BrowserStore
    let level: SettingLevel
    @Environment(LiveFolders.self) private var liveFolders

    var body: some View {
        let key = Settings.stackNames
        let layers = store.state.settingLayers(at: level, device: store.settings.deviceSettings)
        let canSet = key.canBeSet(at: level)
        let isSetHere = layers.isSet(key, at: level)
        let current = layers.resolve(key).value
        let availability = liveFolders.stackNamingAvailability
        HStack(spacing: 11) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Stack names")
                Text(LiveFolderWording.stackNamingExplanation(current, device: "Mac", availability: availability))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                LevelNote(store: store, level: level, isSetHere: isSetHere, canSet: canSet) {
                    store.set(key, to: nil, at: level)
                }
            }
            Spacer()
            Picker("Stack names", selection: Binding(get: { current }, set: { naming in
                // The one that already applies isn't set again: that would pin it at this level.
                if naming != current { store.set(key, to: naming, at: level) }
            })) {
                ForEach(LiveFolderWording.stackNamingChoices(canName: liveFolders.canNameStacks, current: current),
                        id: \.self) { naming in
                    Text(LiveFolderWording.stackNamingTitle(naming)).tag(naming)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .disabled(!canSet)
        }
        .opacity(canSet ? 1 : 0.45)
        .modifier(SetHereEdge(isSetHere: isSetHere))
    }
}

/// Under a setting's title: "Set on this Mac." and Reset when it's set at the level shown, or where it
/// can be set when it can't be here.
private struct LevelNote: View {
    let store: BrowserStore
    let level: SettingLevel
    let isSetHere: Bool
    let canSet: Bool
    let reset: () -> Void

    var body: some View {
        if isSetHere {
            HStack(spacing: 5) {
                Text(LiveFolderWording.setHere(level, device: "Mac", name: levelName))
                Button("Reset", action: reset)
                    .buttonStyle(.plain)
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.brandCyan)
                    .help("Go back to what \(belowName) says")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        } else if !canSet {
            Text("Set everywhere or on this Mac.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var levelName: String? {
        switch level {
        case .profile(let id): store.state.profiles.first { $0.id == id }?.name
        case .space(let id): store.state.space(id)?.name
        case .everywhere, .device: nil
        }
    }

    /// Where Reset goes back to.
    private var belowName: String {
        switch level {
        case .everywhere: "the default"
        case .device: "Everywhere"
        case .profile: "this Mac"
        case .space: "the profile"
        }
    }
}

/// Who's signed in and where the GitHub app is installed; Sign In when no one is.
private struct AccountRow: View {
    let store: BrowserStore
    @State private var confirmsSignOut = false
    @Environment(LiveFolders.self) private var liveFolders
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let login = liveFolders.login {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Account")
                    Text(verbatim: (login.isEmpty ? "Signed in. " : "\(login). ") + LiveFolderWording.installedOn(liveFolders.installations))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Revoke on GitHub") { openGitHubPage(GitHubApp.authorizationsURL, store: store, openWindow: openWindow) }
                        .buttonStyle(.link)
                        .font(.caption)
                        .help("Take back Cormorant's access to your GitHub account, on every device")
                }
                Spacer()
                Button("Manage on GitHub") { openGitHubPage(GitHubApp.installURL, store: store, openWindow: openWindow) }
                    .help("Choose the accounts and organizations Cormorant's GitHub app is installed on")
                Button("Sign Out") { confirmsSignOut = true }
            }
            .confirmationDialog("Sign out of GitHub?", isPresented: $confirmsSignOut) {
                Button("Sign Out", role: .destructive) { liveFolders.signOut() }
            } message: {
                Text("Cormorant forgets your GitHub sign-in on every device that shares this iCloud Keychain. The folder and what it shows stay.")
            }
        } else {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Account")
                    Text("Not signed in")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Sign In") { openWindow(id: GitHubSignInView.windowID) }
            }
        }
    }
}

/// No GitHub folder yet: one to add to the Space in front.
private struct AddFolderRow: View {
    let store: BrowserStore
    @Environment(LiveFolders.self) private var liveFolders

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(LiveFolder.defaultGitHubName)
                Text("Adds a folder of the pull requests you opened and those waiting on your review to the top of \(spaceName)'s pinned list.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Add Folder") {
                guard let folder = store.addGitHubLiveFolder(inSpace: store.state.activeSpaceID) else { return }
                Task { await liveFolders.refresh(folder.id, force: true) }
            }
        }
    }

    private var spaceName: String {
        let space = store.state.activeSpace
        return space.isIncognito ? Space.default.name : space.name
    }
}

/// The folder's own settings: name, Space, icon, what it shows, what's hidden from it, when it last
/// updated, and Delete.
private struct GitHubFolderRows: View {
    let store: BrowserStore
    let folder: LiveFolder
    @State private var name = ""
    @State private var confirmsDelete = false
    @State private var showsHidden = false
    @FocusState private var nameFocused: Bool
    @Environment(LiveFolders.self) private var liveFolders

    var body: some View {
        LabeledContent("Name") {
            TextField("Name", text: $name)
                .labelsHidden()
                .frame(maxWidth: 200)
                .focused($nameFocused)
                .onSubmit(saveName)
                .onChange(of: nameFocused) { _, focused in if !focused { saveName() } }
        }
        .onAppear { name = folder.name }
        .onChange(of: folder.name) { _, saved in if !nameFocused { name = saved } }

        Picker("Space", selection: Binding(get: { folder.spaceID }, set: { store.moveLiveFolder(folder.id, toSpace: $0) })) {
            ForEach(store.state.switchableSpaces.filter { $0.id != Space.incognitoID }) { space in
                Label { Text(space.name.isEmpty ? "Untitled Space" : space.name) } icon: {
                    Image(nsImage: SpaceBadge.pickerImage(for: space))
                }
                .tag(space.id)
            }
        }

        Picker("Icon", selection: Binding(get: { folder.icon }, set: { store.setLiveFolderIcon(folder.id, $0) })) {
            Label { Text("GitHub") } icon: { Image(nsImage: Self.pickerIcon(octicon: .markGitHub)) }
                .tag(String?.none)
            Divider()
            ForEach(Folder.icons, id: \.self) { icon in
                Label { Text(Self.iconName(icon)) } icon: { Image(nsImage: Self.pickerIcon(symbol: icon)) }
                    .tag(String?.some(icon))
            }
        }

        ShowsRows(store: store, folder: folder)

        HiddenRows(folder: folder, showsHidden: $showsHidden)

        UpdatedRow(folder: folder)

        Button("Delete Live Folder", role: .destructive) { confirmsDelete = true }
            .buttonStyle(.plain)
            .foregroundStyle(.red)
            .confirmationDialog("Delete \(folder.name)?", isPresented: $confirmsDelete) {
                Button("Delete", role: .destructive) { store.deleteLiveFolder(folder.id) }
            } message: {
                Text("It goes from every device. Your pull requests stay on GitHub, and you can add the folder again here.")
            }
    }

    private func saveName() {
        store.renameLiveFolder(folder.id, to: name)
        name = store.state.liveFolder(folder.id)?.name ?? name
    }

    /// "bolt.fill" → "Bolt".
    /// The Icon pop-up's images, in the menu's text color, with room before their titles.
    static func pickerIcon(octicon: Octicon) -> NSImage {
        MenuImages.image(key: "picker/octicon/\(octicon.rawValue)", template: true) {
            octicon.image(size: 14).frame(width: 16, height: 16).padding(.trailing, MenuImages.pickerGap)
        }
    }

    static func pickerIcon(symbol: String) -> NSImage {
        MenuImages.image(key: "picker/symbol/\(symbol)", template: true) {
            Image(systemName: symbol).font(.system(size: 13)).frame(width: 16, height: 16)
                .padding(.trailing, MenuImages.pickerGap)
        }
    }

    static func iconName(_ symbol: String) -> String {
        switch symbol {
        case "chevron.left.forwardslash.chevron.right": return "Code"
        case "globe.americas.fill": return "Globe"
        case "bubble.left.fill": return "Speech Bubble"
        case "person.2.fill": return "People"
        case "fork.knife": return "Fork and Knife"
        case "music.note": return "Music"
        default:
            return symbol.split(separator: ".").first.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? symbol
        }
    }
}

/// What the folder shows: each filter with how many pull requests it matches now, and the total.
/// Changing one refreshes the folder at once.
private struct ShowsRows: View {
    let store: BrowserStore
    let folder: LiveFolder
    /// Repositories turned off, kept so turning them back on (while Settings is open) brings them back.
    @State private var stashedRepositories: [String] = []
    /// "These repositories" turned on with none yet: Add Repository shows.
    @State private var wantsRepositories = false
    @State private var newRepository = ""
    @State private var isAdding = false
    @State private var addFailed = false
    @FocusState private var addFocused: Bool
    @Environment(LiveFolders.self) private var liveFolders

    private var filters: GitHubPullRequestFilters { folder.source.gitHubFilters ?? .default }

    var body: some View {
        let status = liveFolders.status(folder.id)
        // Every account the app is installed on, and any the folder still names that it isn't.
        let owners = liveFolders.installations + filters.owners.filter { !liveFolders.installations.contains($0) }
        let repositoriesOn = !filters.repositories.isEmpty || wantsRepositories
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Shows")
                Spacer()
                if status.lastSuccessAt != nil {
                    Text(LiveFolderWording.total(liveFolders.listedRows(folder).count { !$0.isMerged }))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.bottom, 2)
            filterRow(.createdByMe, isOn: filters.createdByMe, status: status) { $0.createdByMe = $1 }
            filterRow(.reviewRequestedOfMe, isOn: filters.reviewRequestedOfMe, status: status) { $0.reviewRequestedOfMe = $1 }
            ForEach(owners, id: \.self) { owner in
                filterRow(.owner(owner), isOn: filters.owners.contains(owner), status: status) { filters, on in
                    filters.owners.removeAll { $0 == owner }
                    if on { filters.owners.append(owner) }
                }
            }
            filterRow(.repositories, isOn: repositoriesOn, status: status) { filters, on in
                if on {
                    filters.repositories = stashedRepositories
                    wantsRepositories = stashedRepositories.isEmpty
                    isAdding = stashedRepositories.isEmpty
                } else {
                    stashedRepositories = filters.repositories
                    filters.repositories = []
                    wantsRepositories = false
                    isAdding = false
                }
            }
            if repositoriesOn {
                FlowLayout(spacing: 6) {
                    ForEach(filters.repositories, id: \.self) { repository in
                        HStack(spacing: 5) {
                            Text(verbatim: repository)
                            Button {
                                change { $0.repositories.removeAll { $0 == repository } }
                            } label: {
                                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help("Remove \(repository)")
                            .accessibilityLabel("Remove \(repository)")
                        }
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.quaternary, in: .rect(cornerRadius: 6))
                    }
                    if isAdding {
                        TextField("owner/name", text: $newRepository)
                            .textFieldStyle(.roundedBorder)
                            .font(.caption)
                            .frame(width: 170)
                            .focused($addFocused)
                            .onSubmit(addRepository)
                            .onExitCommand { isAdding = false }
                            .onAppear { addFocused = true }
                    } else {
                        Button("Add Repository") { isAdding = true }
                            .font(.caption)
                    }
                }
                .padding(.leading, 22)
                if addFailed {
                    Text("Type a repository as owner/name, as in github.com/owner/name.")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.leading, 22)
                }
            }
        }
    }

    private func filterRow(_ filter: GitHubSearch.Filter, isOn: Bool, status: LiveFolderStatus,
                           set: @escaping (inout GitHubPullRequestFilters, Bool) -> Void) -> some View {
        HStack {
            Toggle(LiveFolderWording.title(filter), isOn: Binding(get: { isOn }, set: { on in change { set(&$0, on) } }))
                .toggleStyle(.checkbox)
            Spacer()
            if let count = status.counts[filter] {
                Text("\(count)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func addRepository() {
        guard let name = LiveFolderWording.repositoryName(newRepository) else {
            addFailed = true
            return
        }
        addFailed = false
        newRepository = ""
        isAdding = false
        wantsRepositories = false
        change { if !$0.repositories.contains(name) { $0.repositories.append(name) } }
    }

    /// Saves the folder's filters and refreshes it with them, once any refresh under way is done.
    private func change(_ edit: (inout GitHubPullRequestFilters) -> Void) {
        var changed = filters
        edit(&changed)
        guard changed != filters else { return }
        store.setGitHubFilters(folder.id, changed)
        let id = folder.id
        Task {
            while liveFolders.refreshing.contains(id) { try? await Task.sleep(for: .milliseconds(200)) }
            await liveFolders.refresh(id, force: true)
        }
    }
}

/// "Hidden: N", and with Show, each hidden pull request with Unhide.
private struct HiddenRows: View {
    let folder: LiveFolder
    @Binding var showsHidden: Bool
    @Environment(LiveFolders.self) private var liveFolders

    var body: some View {
        let hidden = liveFolders.hiddenRows(folder)
        HStack {
            Text("Hidden: \(hidden.count)")
            Spacer()
            Button(showsHidden ? "Hide List" : "Show") { showsHidden.toggle() }
                .disabled(hidden.isEmpty)
        }
        if showsHidden {
            ForEach(hidden, id: \.hidden.id) { item in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        if let pullRequest = item.pullRequest {
                            Text(verbatim: pullRequest.title).lineLimit(1)
                            Text(verbatim: LiveFolderWording.subtitle(pullRequest) + " · " + Self.until(item.hidden))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("A pull request not in the last list")
                            Text(Self.until(item.hidden))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Unhide") { liveFolders.unhide(item.hidden.id, in: folder.id) }
                }
                .padding(.leading, 12)
            }
        }
    }

    static func until(_ hidden: HiddenPullRequest) -> String {
        guard let until = hidden.until else { return "Until it changes" }
        let calendar = Calendar.current
        let time = until.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(until) { return "Until \(time)" }
        if calendar.isDateInTomorrow(until) { return calendar.startOfDay(for: until) == until ? "Until tomorrow" : "Until tomorrow, \(time)" }
        return "Until \(until.formatted(date: .abbreviated, time: .shortened))"
    }
}

/// "Updated N minutes ago" (and why not since, when a refresh failed), with Refresh.
private struct UpdatedRow: View {
    let folder: LiveFolder
    @Environment(LiveFolders.self) private var liveFolders

    var body: some View {
        let status = liveFolders.status(folder.id)
        let refreshing = liveFolders.refreshing.contains(folder.id)
        HStack {
            TimelineView(.periodic(from: .now, by: 60)) { timeline in
                VStack(alignment: .leading, spacing: 2) {
                    Text(LiveFolderWording.updated(status.lastSuccessAt, now: timeline.date))
                    if let problem = status.problem {
                        Text(problem.explanation())
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Spacer()
            if refreshing { ProgressView().controlSize(.small) }
            Button("Refresh") { Task { await liveFolders.refresh(folder.id, force: true) } }
                .disabled(refreshing || !liveFolders.isSignedIn)
        }
    }
}

/// Lays its views out in rows, wrapping to the next when one is full (the repository chips).
private struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: .unspecified)
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if needed > width, !row.indices.isEmpty {
                rows.append(row)
                row = Row()
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}
