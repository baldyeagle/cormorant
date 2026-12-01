import CormorantCore
import CormorantLiveFolders
import Foundation
import Testing
@testable import CormorantBrowser

@Suite struct LiveFolderHelperTests {
    @Test func samePageIgnoresFragmentQueryAndSlash() {
        let url = URL(string: "https://github.com/octocat/cormorant/pull/66")!
        #expect(LiveFolderWording.isSamePage(URL(string: "https://GitHub.com/octocat/cormorant/pull/66/#top"), url))
        #expect(LiveFolderWording.isSamePage(URL(string: "https://github.com/octocat/cormorant/pull/66?w=1"), url))
        #expect(!LiveFolderWording.isSamePage(URL(string: "https://github.com/octocat/cormorant/pull/66/files"), url))
        #expect(!LiveFolderWording.isSamePage(URL(string: "https://github.com/octocat/cormorant/pull/6"), url))
        #expect(!LiveFolderWording.isSamePage(nil, url))
    }

    @Test func layersAtALevelLeaveOutTheMoreSpecificOnes() {
        let profile = Profile(name: "Work")
        let space = Space(name: "Workspace", profileID: profile.id)
        var state = BrowserState(spaces: [.default, space], profiles: [.default, profile])
        let key = Settings.gitHubLiveFolders
        state.everywhereSettings[key.name] = .bool(false)
        let device: SettingValues = [key.name: .bool(true)]

        let everywhere = state.settingLayers(at: .everywhere, device: device)
        #expect(everywhere.resolve(key).value == false)
        #expect(everywhere.resolve(key).level == .everywhere)
        #expect(everywhere.isSet(key, at: .everywhere))
        #expect(everywhere.resolve(key, below: .everywhere).value == true)

        let mac = state.settingLayers(at: .device, device: device)
        #expect(mac.resolve(key).value == true)
        #expect(mac.resolve(key).level == .device)
        #expect(mac.isSet(key, at: .device))
        #expect(mac.resolve(key, below: .device).value == false)

        // The setting can't be set for a profile or a Space: there it reads what this Mac says.
        let inProfile = state.settingLayers(at: .profile(profile.id), device: device)
        #expect(inProfile.resolve(key).value == true)
        #expect(!inProfile.isSet(key, at: .profile(profile.id)))
        let inSpace = state.settingLayers(at: .space(space.id), device: device)
        #expect(inSpace.resolve(key).value == true)
        #expect(!inSpace.isSet(key, at: .space(space.id)))
        #expect(inSpace.profile?.id == profile.id)
    }

    @Test func repositoryNameTakesANameOrItsAddress() {
        #expect(LiveFolderWording.repositoryName(" octocat/cascade ") == "octocat/cascade")
        #expect(LiveFolderWording.repositoryName("https://github.com/octocat/cascade/") == "octocat/cascade")
        #expect(LiveFolderWording.repositoryName("https://github.com/octocat/cascade/pull/12") == "octocat/cascade")
        #expect(LiveFolderWording.repositoryName("github.com/octocat/cascade.git") == "octocat/cascade")
        #expect(LiveFolderWording.repositoryName("octocat") == nil)
        #expect(LiveFolderWording.repositoryName("octocat/cascade is:closed") == nil)
        #expect(LiveFolderWording.repositoryName("https://example.com/octocat/cascade") == nil)
    }

    @Test func signInErrorsSayWhatHappened() {
        #expect(LiveFolderWording.signInError(.offline) == "Couldn't reach GitHub.")
        #expect(LiveFolderWording.signInError(.failed("bad_verification_code")) == "GitHub said: bad_verification_code")
    }
}
