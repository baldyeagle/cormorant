import Foundation

// MARK: - Settings at levels
//
// A setting can be set at four levels, and the most specific one that has it wins:
// a Space, then its profile, then this device, then everywhere; else the setting's default. Each setting
// says which levels it can be set at (`SettingKey.levels`): "Open in the GitHub app" makes sense per
// device, not per Space. Everywhere's values sync (`BrowserState.everywhereSettings`), and so do a Space's
// and a profile's (their `settings`); this device's stay on it (`AppSettings.deviceSettings`).

/// Where a setting's value is set.
public enum SettingLevel: Hashable, Sendable {
    case everywhere
    case device
    case profile(UUID)
    case space(UUID)

    public var kind: Kind {
        switch self {
        case .everywhere: .everywhere
        case .device: .device
        case .profile: .profile
        case .space: .space
        }
    }

    public enum Kind: Hashable, Sendable, CaseIterable {
        case everywhere, device, profile, space
    }
}

/// A stored setting value: what JSON (and sync) can carry as one field.
public enum SettingValue: Hashable, Sendable, Codable {
    case bool(Bool)
    case int(Int)
    case string(String)

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let int = try? container.decode(Int.self) {
            self = .int(int)
        } else {
            self = .string(try container.decode(String.self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        }
    }
}

/// Setting values by `SettingKey.name`, at one level.
public typealias SettingValues = [String: SettingValue]

/// A type a setting can hold.
public protocol SettingValueConvertible: Sendable, Equatable {
    init?(setting: SettingValue)
    var setting: SettingValue { get }
}

extension Bool: SettingValueConvertible {
    public init?(setting: SettingValue) {
        guard case .bool(let value) = setting else { return nil }
        self = value
    }

    public var setting: SettingValue { .bool(self) }
}

extension String: SettingValueConvertible {
    public init?(setting: SettingValue) {
        guard case .string(let value) = setting else { return nil }
        self = value
    }

    public var setting: SettingValue { .string(self) }
}

/// What a live folder's stacks are called: by Apple's on-device model (`StackName`, the same on every
/// device; where none's made yet, or this device has no model, as from titles), from what their pull
/// requests' titles or branches share, or by number ("Stack #677").
public enum StackNaming: String, CaseIterable, Sendable, SettingValueConvertible {
    case appleIntelligence, titles, number

    public init?(setting: SettingValue) {
        guard case .string(let value) = setting, let naming = StackNaming(rawValue: value) else { return nil }
        self = naming
    }

    public var setting: SettingValue { .string(rawValue) }
}

/// A setting: its stored name, its default, and the levels it can be set at.
public struct SettingKey<Value: SettingValueConvertible>: Sendable {
    public let name: String
    public let defaultValue: Value
    public let levels: Set<SettingLevel.Kind>

    public init(_ name: String, default defaultValue: Value, levels: Set<SettingLevel.Kind>) {
        self.name = name
        self.defaultValue = defaultValue
        self.levels = levels
    }

    public func canBeSet(at level: SettingLevel) -> Bool { levels.contains(level.kind) }
}

/// A setting's value where it's read, and the level it came from (nil: its default).
public struct ResolvedSetting<Value: SettingValueConvertible>: Equatable {
    public let value: Value
    public let level: SettingLevel?
}

/// The values every level holds, for one place: a Space, its profile, this device, everywhere.
public struct SettingLayers: Equatable, Sendable {
    public var space: (id: UUID, values: SettingValues)?
    public var profile: (id: UUID, values: SettingValues)?
    public var device: SettingValues
    public var everywhere: SettingValues

    public init(space: (id: UUID, values: SettingValues)? = nil, profile: (id: UUID, values: SettingValues)? = nil,
                device: SettingValues = [:], everywhere: SettingValues = [:]) {
        self.space = space
        self.profile = profile
        self.device = device
        self.everywhere = everywhere
    }

    public static func == (lhs: SettingLayers, rhs: SettingLayers) -> Bool {
        lhs.space?.id == rhs.space?.id && lhs.space?.values == rhs.space?.values
            && lhs.profile?.id == rhs.profile?.id && lhs.profile?.values == rhs.profile?.values
            && lhs.device == rhs.device && lhs.everywhere == rhs.everywhere
    }

    /// The levels from most specific to least, each with its values.
    public var ordered: [(SettingLevel, SettingValues)] {
        var levels: [(SettingLevel, SettingValues)] = []
        if let space { levels.append((.space(space.id), space.values)) }
        if let profile { levels.append((.profile(profile.id), profile.values)) }
        levels.append((.device, device))
        levels.append((.everywhere, everywhere))
        return levels
    }

    /// The most specific value the key can have here: from a level it can be set at, of its type.
    public func resolve<Value>(_ key: SettingKey<Value>) -> ResolvedSetting<Value> {
        resolve(key, below: nil)
    }

    /// What the key would be without `level` and the levels more specific than it: what Reset at that
    /// level goes back to.
    public func resolve<Value>(_ key: SettingKey<Value>, below level: SettingLevel?) -> ResolvedSetting<Value> {
        var levels = ordered
        if let level, let index = levels.firstIndex(where: { $0.0 == level }) { levels.removeFirst(index + 1) }
        for (level, values) in levels where key.canBeSet(at: level) {
            if let stored = values[key.name], let value = Value(setting: stored) {
                return ResolvedSetting(value: value, level: level)
            }
        }
        return ResolvedSetting(value: key.defaultValue, level: nil)
    }

    /// Whether `level` itself holds a value for the key.
    public func isSet<Value>(_ key: SettingKey<Value>, at level: SettingLevel) -> Bool {
        guard key.canBeSet(at: level) else { return false }
        return ordered.first { $0.0 == level }?.1[key.name].flatMap(Value.init(setting:)) != nil
    }
}

extension BrowserState {
    /// The values that apply at `level`, for Settings editing that level: its own and every level
    /// below it (a profile's doesn't depend on which of its Spaces; a Space's is read with its
    /// profile's). What a setting shows there is `resolve` of these, whether it's set there `isSet`,
    /// and what Reset goes back to `resolve(_:below:)`. `device`: this device's values.
    public func settingLayers(at level: SettingLevel, device: SettingValues) -> SettingLayers {
        switch level {
        case .everywhere:
            return SettingLayers(everywhere: everywhereSettings)
        case .device:
            return SettingLayers(device: device, everywhere: everywhereSettings)
        case .profile(let id):
            let profile = profiles.first { $0.id == id }
            return SettingLayers(profile: profile.map { ($0.id, $0.settings) }, device: device, everywhere: everywhereSettings)
        case .space(let id):
            let space = spaces.first { $0.id == id }
            let profile = space.flatMap { space in profiles.first { $0.id == space.profileID } }
            return SettingLayers(space: space.map { ($0.id, $0.settings) }, profile: profile.map { ($0.id, $0.settings) },
                                 device: device, everywhere: everywhereSettings)
        }
    }
}

// MARK: - The settings

public enum Settings {
    /// GitHub's live folders: shown and refreshed, or not (the folder and its filters stay either way).
    public static let gitHubLiveFolders = SettingKey("liveFolders.gitHub", default: true, levels: [.everywhere, .device])
    /// What a live folder's stacks are called (`StackNaming`).
    public static let stackNames = SettingKey("liveFolders.stackNames", default: StackNaming.appleIntelligence,
                                              levels: [.everywhere, .device])
    /// A pull request opens in GitHub's app when it's installed (iPhone), instead of in a tab.
    public static let opensPullRequestsInGitHubApp = SettingKey(
        "liveFolders.gitHub.opensInApp", default: true, levels: [.everywhere, .device])
}
