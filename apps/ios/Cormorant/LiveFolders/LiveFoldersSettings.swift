import CormorantBrowser
import CormorantCore
import CormorantLiveFolders
import SwiftUI

// MARK: - Settings › Live Folders
//
// One group per source (GitHub's, for now): its switch, "Open in the GitHub app", the account, then
// the folder's own settings (name, Space, what it shows, icon), when it last updated, and Delete.
// The pill at the top right picks the level a setting is changed at: everywhere, this iPhone, a
// profile, a Space. A row set at that level gets a cyan edge and a Reset; a row that can't be set
// there is dimmed. The folder's own rows belong to the synced folder, so only Everywhere changes them.

/// Settings' row for the Live Folders page.
struct LiveFoldersSettingsLink: View {
    @Environment(BrowserStore.self) private var store

    var body: some View {
        Section {
            NavigationLink(value: SettingsPage.liveFolders) {
                LabeledContent("Live Folders", value: store.state.gitHubLiveFolder?.name ?? "None")
            }
            .accessibilityIdentifier("LiveFoldersSettingsLink")
        } footer: {
            Text("Pinned folders that fill themselves, like your open pull requests on GitHub.")
        }
    }
}

struct LiveFoldersSettings: View {
    @Environment(BrowserStore.self) private var store
    @Environment(LiveFolders.self) private var liveFolders
    /// Everywhere each time the page opens.
    @State private var level: SettingLevel = .everywhere
    @State private var confirmsDelete = false

    private var folder: LiveFolder? { store.state.gitHubLiveFolder }

    var body: some View {
        Form {
            Section {
                LevelToggle(key: Settings.gitHubLiveFolders, level: level) {
                    HStack(spacing: 12) {
                        Image(.octiconMarkGitHub)
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 24, height: 24)
                            .foregroundStyle(.primary)
                            .accessibilityHidden(true)
                        Text("GitHub")
                    }
                }
                .accessibilityIdentifier("GitHubLiveFoldersToggle")
                LevelToggle(key: Settings.opensPullRequestsInGitHubApp, level: level) {
                    Text("Open in the GitHub app")
                }
                .accessibilityIdentifier("OpensInGitHubAppToggle")
                StackNamesLink(level: level)
                NavigationLink {
                    GitHubAccountSettings()
                } label: {
                    LabeledContent("Account", value: accountSummary)
                }
                if let folder {
                    folderRows(folder)
                        .disabled(level != .everywhere)
                } else {
                    Button("Add Pull Requests Folder") {
                        guard let folder = store.addGitHubLiveFolder(inSpace: spaceForNewFolder) else { return }
                        Task { await liveFolders.refresh(folder.id, force: true) }
                    }
                    .disabled(level != .everywhere)
                }
            } header: {
                Text("GitHub")
            } footer: {
                Text(footer)
            }
        }
        .navigationTitle("Live Folders")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                SettingLevelPicker(level: $level)
            }
        }
        .confirmationDialog("Delete Live Folder?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete Live Folder", role: .destructive) {
                if let folder { store.deleteLiveFolder(folder.id) }
            }
        } message: {
            Text("It goes from every device. Your pull requests stay on GitHub.")
        }
    }

    private var accountSummary: String {
        switch liveFolders.login {
        case nil: "Not signed in"
        case "": "Signed in"
        case let login?: login
        }
    }

    /// Never Incognito: a new folder there goes to Home.
    private var spaceForNewFolder: UUID {
        store.state.activeSpaceID == Space.incognitoID ? Space.defaultID : store.state.activeSpaceID
    }

    private var footer: String {
        var text = "The button at the top right picks what you're changing: everywhere, this iPhone, a profile or a Space. Reset goes back to the level below."
        if folder == nil {
            let space = store.state.spaces.first { $0.id == spaceForNewFolder }?.name ?? "Home"
            text = "Adds a folder of your open pull requests to \(space)'s pinned tabs. " + text
        }
        return text
    }

    @ViewBuilder
    private func folderRows(_ folder: LiveFolder) -> some View {
        NavigationLink {
            LiveFolderNameSettings(folderID: folder.id)
        } label: {
            LabeledContent("Name") { Text(verbatim: folder.name) }
        }
        NavigationLink {
            LiveFolderSpaceSettings(folderID: folder.id)
        } label: {
            LabeledContent("Space", value: store.state.spaces.first { $0.id == folder.spaceID }?.name ?? "Home")
        }
        NavigationLink {
            LiveFolderShowsSettings(folderID: folder.id)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Shows")
                Text(LiveFolderWording.summary(folder.source.gitHubFilters ?? .default))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("LiveFolderShowsLink")
        NavigationLink {
            LiveFolderIconSettings(folderID: folder.id)
        } label: {
            LabeledContent("Icon") {
                LiveFolderGlyph(icon: folder.icon, accent: store.state.spaces.first { $0.id == folder.spaceID }?.color.color ?? .accentColor,
                                size: 17)
            }
        }
        LabeledContent {
            Button("Refresh") { Task { await liveFolders.refresh(folder.id, force: true) } }
                .buttonStyle(.borderless)
                .disabled(!liveFolders.isSignedIn || liveFolders.refreshing.contains(folder.id))
        } label: {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text(LiveFolderWording.status(liveFolders.status(folder.id),
                                              isRefreshing: liveFolders.refreshing.contains(folder.id), now: context.date))
            }
            // Dimmed with the rest of the folder's rows (the label isn't a control, so `disabled` leaves it).
            .foregroundStyle(level == .everywhere ? .primary : .tertiary)
        }
        Button("Delete Live Folder", role: .destructive) { confirmsDelete = true }
    }
}

// MARK: Levels

extension SettingLevel {
    /// As the level pill and its menu say it.
    func name(in state: BrowserState) -> String {
        switch self {
        case .everywhere: "Everywhere"
        case .device: "This iPhone"
        case .profile(let id): state.profiles.first { $0.id == id }?.name ?? "Profile"
        case .space(let id): state.spaces.first { $0.id == id }?.name ?? "Space"
        }
    }
}

/// The nav bar's pill: which level the page's settings are changed at. Everywhere, This iPhone, then
/// the profiles (when there's more than one) and the Spaces.
struct SettingLevelPicker: View {
    @Environment(BrowserStore.self) private var store
    @Binding var level: SettingLevel

    var body: some View {
        Menu {
            Picker("Settings For", selection: $level) {
                Text("Everywhere").tag(SettingLevel.everywhere)
                Text("This iPhone").tag(SettingLevel.device)
            }
            if store.state.profiles.count > 1 {
                Section("Profiles") {
                    Picker("Profiles", selection: $level) {
                        ForEach(store.state.profiles) { profile in
                            Text(profile.name).tag(SettingLevel.profile(profile.id))
                        }
                    }
                }
            }
            Section("Spaces") {
                Picker("Spaces", selection: $level) {
                    ForEach(store.state.switchableSpaces.filter { $0.id != Space.incognitoID }) { space in
                        Text(space.name).tag(SettingLevel.space(space.id))
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(level.name(in: store.state))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)
        }
        .pickerStyle(.inline)
        .accessibilityLabel("Settings For")
        .accessibilityValue(level.name(in: store.state))
        .accessibilityIdentifier("SettingLevelPicker")
    }
}

/// A switch for a setting with levels, at the level the page's pill chose: what applies there, set
/// there or from a level below. Set at that very level, it gets a cyan edge and a Reset; a level it
/// can't be set at dims it.
struct LevelToggle<Title: View>: View {
    @Environment(BrowserStore.self) private var store
    let key: SettingKey<Bool>
    let level: SettingLevel
    @ViewBuilder let title: Title

    var body: some View {
        let layers = store.state.settingLayers(at: level, device: store.settings.deviceSettings)
        let canSet = key.canBeSet(at: level)
        let isSetHere = canSet && layers.isSet(key, at: level)
        Toggle(isOn: Binding(get: { layers.resolve(key).value }, set: { store.set(key, to: $0, at: level) })) {
            VStack(alignment: .leading, spacing: 2) {
                title
                if isSetHere {
                    HStack(spacing: 4) {
                        Text(LiveFolderWording.setHere(level, device: "iPhone", name: level.name(in: store.state)))
                            .foregroundStyle(.secondary)
                        Button("Reset") { store.set(key, to: nil, at: level) }
                            .buttonStyle(.borderless)
                            .fontWeight(.semibold)
                            .foregroundStyle(Color(.brandCyan))
                            .accessibilityIdentifier("ResetSetting")
                    }
                    .font(.footnote)
                }
            }
        }
        .disabled(!canSet)
        .listRowBackground(isSetHere ? SetHereBackground() : nil)
    }
}

/// A grouped row's background with the cyan edge that says "set at this level".
private struct SetHereBackground: View {
    var body: some View {
        Color(.secondarySystemGroupedBackground)
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color(.brandCyan))
                    .frame(width: 3)
                    .padding(.vertical, 11)
            }
            .accessibilityHidden(true)
    }
}

// MARK: Stack names

/// Settings › Live Folders' Stack Names row: what applies at the page's level, with the cyan edge when
/// it's set there; dimmed at a level it can't be set at.
private struct StackNamesLink: View {
    @Environment(BrowserStore.self) private var store
    let level: SettingLevel

    var body: some View {
        let key = Settings.stackNames
        let layers = store.state.settingLayers(at: level, device: store.settings.deviceSettings)
        let canSet = key.canBeSet(at: level)
        let setHere = canSet && layers.isSet(key, at: level)
            ? LiveFolderWording.setHere(level, device: "iPhone", name: level.name(in: store.state)) : nil
        NavigationLink {
            StackNamesSettings(level: level)
        } label: {
            LabeledContent {
                Text(LiveFolderWording.stackNamingTitle(layers.resolve(key).value))
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Stack Names")
                    if let setHere {
                        Text(setHere)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .disabled(!canSet)
        .listRowBackground(setHere != nil ? SetHereBackground() : nil)
        .accessibilityIdentifier("StackNamesLink")
    }
}

/// Settings › Live Folders › Stack Names: the choices at the page's level, each with an example, the
/// one that applies checked; what it does below, and Reset when it's set at this level.
private struct StackNamesSettings: View {
    @Environment(BrowserStore.self) private var store
    @Environment(LiveFolders.self) private var liveFolders
    let level: SettingLevel

    var body: some View {
        let key = Settings.stackNames
        let layers = store.state.settingLayers(at: level, device: store.settings.deviceSettings)
        let current = layers.resolve(key).value
        let availability = liveFolders.stackNamingAvailability
        let canName = liveFolders.canNameStacks
        Form {
            Section {
                ForEach(LiveFolderWording.stackNamingChoices(canName: canName, current: current), id: \.self) { naming in
                    Button {
                        // The one that already applies isn't set again: that would pin it at this level.
                        if naming != current { store.set(key, to: naming, at: level) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                // The label colours, not `.primary`: in a button's label that's the tint.
                                Text(LiveFolderWording.stackNamingTitle(naming))
                                    .foregroundStyle(Color(.label))
                                Text(LiveFolderWording.stackNamingExample(naming))
                                    .font(.footnote)
                                    .foregroundStyle(Color(.secondaryLabel))
                            }
                            Spacer()
                            if naming == current {
                                Image(systemName: "checkmark")
                                    .fontWeight(.semibold)
                                    .foregroundStyle(Color(.brandCyan))
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(naming == current ? .isSelected : [])
                    .accessibilityIdentifier("StackNaming-\(naming.rawValue)")
                }
            } footer: {
                Text(LiveFolderWording.stackNamingExplanation(current, device: "iPhone", availability: availability))
            }
            if layers.isSet(key, at: level) {
                Section {
                    Button("Reset") { store.set(key, to: nil, at: level) }
                        .accessibilityIdentifier("ResetSetting")
                } footer: {
                    let below = LiveFolderWording.stackNamingTitle(layers.resolve(key, below: level).value)
                    Text(LiveFolderWording.setHere(level, device: "iPhone", name: level.name(in: store.state))
                         + " Reset goes back to \(below).")
                }
            }
        }
        .navigationTitle("Stack Names")
        .navigationSubtitle(level.name(in: store.state))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: Account

/// Settings › Live Folders › Account: who's signed in and where the GitHub App is installed, with
/// Manage on GitHub, Sign Out and a link to revoke the app on GitHub; Sign In when signed out.
struct GitHubAccountSettings: View {
    @Environment(BrowserStore.self) private var store
    @Environment(LiveFolders.self) private var liveFolders
    @State private var showsSignIn = false
    @State private var confirmsSignOut = false

    var body: some View {
        Form {
            if liveFolders.isSignedIn {
                // GitHub stopped taking the sign-in (revoked, or the app uninstalled): sign in again here.
                if liveFolders.statuses.values.contains(where: { $0.problem == .signInExpired }) {
                    Section {
                        Button("Sign In Again") { showsSignIn = true }
                    } footer: {
                        Text(LiveFolderProblem.signInExpired.explanation())
                    }
                }
                Section {
                    LabeledContent("Signed In As") {
                        Text(verbatim: liveFolders.login.flatMap { $0.isEmpty ? nil : $0 } ?? "GitHub")
                    }
                    Text(LiveFolderWording.installedOn(liveFolders.installations))
                        .foregroundStyle(.secondary)
                } footer: {
                    Text("Cormorant sees pull requests only in the accounts and organizations its GitHub App is installed on.")
                }
                Section {
                    Button("Manage on GitHub") { LiveFolderOpening.openGitHubPage(GitHubApp.installURL, store: store) }
                }
                Section {
                    Button("Sign Out", role: .destructive) { confirmsSignOut = true }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Signing out here signs out every device that shares your iCloud Keychain. GitHub still lets Cormorant in until you revoke it there.")
                        Button("Revoke on GitHub") {
                            LiveFolderOpening.openGitHubPage(GitHubApp.authorizationsURL, store: store)
                        }
                        .font(.footnote.weight(.semibold))
                        .buttonStyle(.borderless)
                    }
                }
            } else {
                Section {
                    Button("Sign In to GitHub") { showsSignIn = true }
                        .accessibilityIdentifier("GitHubSignInButton")
                } footer: {
                    Text("Cormorant reads your open pull requests through its GitHub App, from this device. Nothing goes through a server, and the sign-in is kept in your iCloud Keychain.")
                }
            }
        }
        .navigationTitle("Account")
        .navigationBarTitleDisplayMode(.inline)
        .task { if liveFolders.isSignedIn { await liveFolders.refreshInstallations() } }
        .sheet(isPresented: $showsSignIn) { GitHubSignInSheet() }
        .confirmationDialog("Sign Out of GitHub?", isPresented: $confirmsSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) { liveFolders.signOut() }
        } message: {
            Text("Live folders stay, empty until you sign in again.")
        }
    }
}

// MARK: The folder's own settings

/// Settings › Live Folders › Name.
struct LiveFolderNameSettings: View {
    @Environment(BrowserStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let folderID: UUID
    @State private var name = ""

    var body: some View {
        Form {
            Section {
                TextField(LiveFolder.defaultGitHubName, text: $name)
                    .submitLabel(.done)
                    .onSubmit {
                        save()
                        dismiss()
                    }
            } footer: {
                Text("Empty keeps the name it has.")
            }
        }
        .navigationTitle("Name")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { name = store.state.liveFolder(folderID)?.name ?? "" }
        .onDisappear(perform: save)
    }

    private func save() {
        guard let folder = store.state.liveFolder(folderID), name != folder.name else { return }
        store.renameLiveFolder(folderID, to: name)
    }
}

/// Settings › Live Folders › Space: which Space's pinned tabs the folder sits in.
struct LiveFolderSpaceSettings: View {
    @Environment(BrowserStore.self) private var store
    let folderID: UUID

    var body: some View {
        let current = store.state.liveFolder(folderID)?.spaceID
        Form {
            Section {
                ForEach(store.state.switchableSpaces.filter { $0.id != Space.incognitoID }) { space in
                    Button {
                        store.moveLiveFolder(folderID, toSpace: space.id)
                    } label: {
                        HStack {
                            SpaceBadge(space: space)
                            Text(space.name)
                                .foregroundStyle(.primary)
                            Spacer()
                            if space.id == current {
                                Image(systemName: "checkmark")
                                    .fontWeight(.semibold)
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                    .accessibilityAddTraits(space.id == current ? .isSelected : [])
                }
            } footer: {
                Text("Pull requests open in tabs in this Space, where you're signed in to GitHub.")
            }
        }
        .navigationTitle("Space")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Settings › Live Folders › Icon: GitHub's mark, or one of the folder icons, drawn on the folder.
struct LiveFolderIconSettings: View {
    @Environment(BrowserStore.self) private var store
    let folderID: UUID

    var body: some View {
        let folder = store.state.liveFolder(folderID)
        let accent = folder.flatMap { folder in store.state.spaces.first { $0.id == folder.spaceID } }?.color.color ?? .accentColor
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 52, maximum: 64), spacing: 12)], spacing: 12) {
                choice(nil, current: folder?.icon, accent: accent)
                ForEach(Folder.icons, id: \.self) { choice($0, current: folder?.icon, accent: accent) }
            }
            .padding(20)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Icon")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func choice(_ icon: String?, current: String?, accent: Color) -> some View {
        let isChosen = icon == current
        return Button {
            store.setLiveFolderIcon(folderID, icon)
        } label: {
            LiveFolderGlyph(icon: icon, accent: accent, size: 24)
                .frame(width: 52, height: 52)
                .background(accent.opacity(isChosen ? 0.22 : 0.1), in: .rect(cornerRadius: 14, style: .continuous))
                .overlay {
                    if isChosen {
                        RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(accent, lineWidth: 2)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(icon.map(Self.name) ?? "GitHub Mark")
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    /// A symbol's name as VoiceOver says it: "globe.americas.fill" as "Globe Americas".
    private static func name(_ symbol: String) -> String {
        if symbol == "chevron.left.forwardslash.chevron.right" { return "Code" }
        return symbol.split(separator: ".").filter { $0 != "fill" }.map { $0.capitalized }.joined(separator: " ")
    }
}

/// Settings › Live Folders › Shows: which pull requests the folder holds, each filter with how many it
/// matches now, the repositories it takes everything from, and the pull requests hidden from it.
struct LiveFolderShowsSettings: View {
    @Environment(BrowserStore.self) private var store
    @Environment(LiveFolders.self) private var liveFolders
    let folderID: UUID
    @State private var addsRepository = false
    @State private var newRepository = ""

    var body: some View {
        if let folder = store.state.liveFolder(folderID), let filters = folder.source.gitHubFilters {
            form(folder, filters: filters)
        } else {
            ContentUnavailableView("No Live Folder", systemImage: "folder")
        }
    }

    private func form(_ folder: LiveFolder, filters: GitHubPullRequestFilters) -> some View {
        let status = liveFolders.status(folder.id)
        let owners = Self.owners(installed: liveFolders.installations, chosen: filters.owners)
        let hidden = liveFolders.hiddenRows(folder)
        return Form {
            Section {
                filterToggle(.createdByMe, status: status, isOn: filters.createdByMe) { $0.createdByMe = $1 }
                filterToggle(.reviewRequestedOfMe, status: status, isOn: filters.reviewRequestedOfMe) {
                    $0.reviewRequestedOfMe = $1
                }
                ForEach(owners, id: \.self) { owner in
                    filterToggle(.owner(owner), status: status, isOn: filters.owners.contains(owner)) { filters, on in
                        filters.owners.removeAll { $0 == owner }
                        if on { filters.owners.append(owner) }
                    }
                }
            } header: {
                HStack {
                    Text("Shows")
                    Spacer()
                    if status.lastSuccessAt != nil {
                        // What the folder shows: hidden ones aren't counted.
                        Text(LiveFolderWording.total(liveFolders.listedRows(folder).count { !$0.isMerged }))
                            .monospacedDigit()
                            .accessibilityIdentifier("LiveFolderTotal")
                    }
                }
            }
            Section {
                ForEach(filters.repositories, id: \.self) { repository in
                    Text(verbatim: repository)
                }
                .onDelete { offsets in
                    change { $0.repositories.remove(atOffsets: offsets) }
                }
                Button("Add Repository", systemImage: "plus") {
                    newRepository = ""
                    addsRepository = true
                }
            } header: {
                HStack {
                    Text(LiveFolderWording.title(.repositories))
                    Spacer()
                    if let count = status.counts[.repositories], !filters.repositories.isEmpty {
                        Text("\(count)").monospacedDigit()
                    }
                }
            } footer: {
                Text("Every open pull request in each, whoever opened it. Swipe one to remove it.")
            }
            Section {
                if hidden.isEmpty {
                    Text("None")
                        .foregroundStyle(.secondary)
                }
                ForEach(hidden, id: \.hidden.id) { item in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            if let pullRequest = item.pullRequest {
                                Text(verbatim: pullRequest.title)
                                    .lineLimit(2)
                                Text(verbatim: LiveFolderWording.subtitle(pullRequest))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("A pull request not in the last list")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        Button("Unhide") { liveFolders.unhide(item.hidden.id, in: folder.id) }
                            .buttonStyle(.borderless)
                    }
                }
            } header: {
                Text("Hidden: \(hidden.count)")
            } footer: {
                Text("Hide a pull request from its long-press menu. It comes back when it changes.")
            }
        }
        .navigationTitle("Shows")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Add Repository", isPresented: $addsRepository) {
            TextField("owner/name", text: $newRepository)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            Button("Add") {
                guard let name = LiveFolderWording.repositoryName(newRepository) else { return }
                change { filters in
                    if !filters.repositories.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                        filters.repositories.append(name)
                    }
                }
            }
            .disabled(LiveFolderWording.repositoryName(newRepository) == nil)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its owner and name, like octocat/hello-world, or its address on GitHub.")
        }
    }

    private func filterToggle(_ filter: GitHubSearch.Filter, status: LiveFolderStatus, isOn: Bool,
                              set: @escaping (inout GitHubPullRequestFilters, Bool) -> Void) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: { on in change { set(&$0, on) } })) {
            HStack {
                Text(verbatim: LiveFolderWording.title(filter))
                Spacer(minLength: 8)
                if let count = status.counts[filter] {
                    Text("\(count)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// The accounts and organizations the app is installed on, then any chosen before that it no
    /// longer is.
    static func owners(installed: [GitHubOwner], chosen: [GitHubOwner]) -> [GitHubOwner] {
        var seen = Set<GitHubOwner>()
        return (installed + chosen).filter { seen.insert($0).inserted }
    }

    /// Changes the folder's filters and refreshes it for them.
    private func change(_ change: (inout GitHubPullRequestFilters) -> Void) {
        guard var filters = store.state.liveFolder(folderID)?.source.gitHubFilters else { return }
        change(&filters)
        store.setGitHubFilters(folderID, filters)
        Task { await liveFolders.refresh(folderID, force: true) }
    }
}
