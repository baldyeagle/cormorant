import Foundation

// MARK: - Keybindings
//
// Each command has a default key (`KeyCommand.defaultCombo`), and the user can give it another, or
// none: their binding replaces the default, which then does nothing (Arc's way). A key belongs to one
// command at most: giving it to one takes it from whichever had it, which is left with none.
// Kept per device for now (`AppSettings.keybindings`); stored as the changes from the defaults only, so
// a later default reaches everyone who hasn't changed that command, and so the changes can later move
// to the synced levels of `SettingLevels.swift`.

/// A key with its modifiers, as a menu shows it: ⇧⌘P.
public struct KeyCombo: Hashable, Sendable, Codable {
    public struct Modifiers: OptionSet, Hashable, Sendable, Codable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let control = Modifiers(rawValue: 1 << 0)
        public static let option = Modifiers(rawValue: 1 << 1)
        public static let shift = Modifiers(rawValue: 1 << 2)
        public static let command = Modifiers(rawValue: 1 << 3)

        /// In the order a Mac menu shows them.
        public var symbols: String {
            (contains(.control) ? "⌃" : "") + (contains(.option) ? "⌥" : "")
                + (contains(.shift) ? "⇧" : "") + (contains(.command) ? "⌘" : "")
        }
    }

    /// A character key, lowercased and unshifted ("p", "[", "1"), or one of `namedKeys`' names.
    public let key: String
    public let modifiers: Modifiers

    /// Keys that type no character, by name, with how they're shown.
    public static let namedKeys: [String: String] = {
        var keys = ["up": "↑", "down": "↓", "left": "←", "right": "→", "return": "↩", "tab": "⇥", "space": "Space"]
        for number in 1...12 { keys["f\(number)"] = "F\(number)" }
        return keys
    }()

    /// Nil for a key that can't be one: none, more than one character, or one that's invisible
    /// (Escape, Delete, a control character).
    public init?(key: String, modifiers: Modifiers) {
        if Self.namedKeys[key] != nil {
            self.key = key
        } else {
            let lowered = key.lowercased()
            guard lowered.count == 1, let scalar = lowered.unicodeScalars.first,
                  !scalar.properties.isWhitespace, scalar.properties.generalCategory != .control,
                  !(0xF700...0xF8FF).contains(scalar.value) // AppKit's function-key characters
            else { return nil }
            self.key = lowered
        }
        self.modifiers = modifiers
    }

    private enum CodingKeys: String, CodingKey { case key, modifiers }

    /// Through `init?(key:modifiers:)`: a key this version can't show (a later one's named key) isn't one.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let key = try container.decode(String.self, forKey: .key)
        let modifiers = try container.decode(Modifiers.self, forKey: .modifiers)
        guard let combo = KeyCombo(key: key, modifiers: modifiers) else {
            throw DecodingError.dataCorruptedError(forKey: .key, in: container, debugDescription: "No such key: \(key)")
        }
        self = combo
    }

    /// As a menu shows it: "⇧⌘P", "⌃1", "⌘↑".
    public var symbols: String { modifiers.symbols + keySymbol }

    public var keySymbol: String { Self.namedKeys[key] ?? key.uppercased() }

    /// One of 1 through 9, for Switch to Space.
    var number: Int? {
        guard let number = Int(key), (1...9).contains(number) else { return nil }
        return number
    }

    /// The same modifiers with another key.
    func with(key: String) -> KeyCombo { KeyCombo(key: key, modifiers: modifiers) ?? self }

    /// The same key with ⇧ too.
    public var shifted: KeyCombo { KeyCombo(key: key, modifiers: modifiers.union(.shift)) ?? self }
}

/// What a key can be bound to: the menu commands, in the Settings page's order.
public enum KeyCommand: String, CaseIterable, Sendable, Codable {
    case openCommandBar, newTab, back, forward, reload, reloadIgnoringCache, find, findNext, findPrevious, pasteAndGo, capture
    case closeTab, reopenClosedTab, duplicateTab, pinTab, copyLink, copyRawURL, tabSwitcher
    case toggleSidebar, closeWindow
    case switchToSpace, newSpace, editSpace

    public enum Group: String, CaseIterable, Sendable {
        case browsing, tabs, window, spaces

        public var title: String {
            switch self {
            case .browsing: "Browsing"
            case .tabs: "Tabs"
            case .window: "Window"
            case .spaces: "Spaces"
            }
        }

        public var commands: [KeyCommand] { KeyCommand.allCases.filter { $0.group == self } }
    }

    public var group: Group {
        switch self {
        case .openCommandBar, .newTab, .back, .forward, .reload, .reloadIgnoringCache, .find, .findNext, .findPrevious,
             .pasteAndGo, .capture: .browsing
        case .closeTab, .reopenClosedTab, .duplicateTab, .pinTab, .copyLink, .copyRawURL, .tabSwitcher: .tabs
        case .toggleSidebar, .closeWindow: .window
        case .switchToSpace, .newSpace, .editSpace: .spaces
        }
    }

    public var title: String {
        switch self {
        case .openCommandBar: "Open Command Bar"
        case .newTab: "New Tab"
        case .back: "Back"
        case .forward: "Forward"
        case .reload: "Reload"
        case .reloadIgnoringCache: "Reload Ignoring Cache"
        case .find: "Find…"
        case .findNext: "Find Next"
        case .findPrevious: "Find Previous"
        case .pasteAndGo: "Paste and Go"
        case .capture: "Capture…"
        case .closeTab: "Close Tab"
        case .reopenClosedTab: "Reopen Closed Tab"
        case .pinTab: "Pin or Unpin Tab"
        case .duplicateTab: "Duplicate Tab"
        case .copyLink: PageCommand.copyURL.title
        case .copyRawURL: PageCommand.copyRawURL.title
        case .tabSwitcher: "Tab Switcher"
        case .toggleSidebar: "Show or Hide Sidebar"
        case .closeWindow: "Close Window"
        case .switchToSpace: "Switch to Space 1–9"
        case .newSpace: "New Space…"
        case .editSpace: "Edit Space…"
        }
    }

    /// Switch to Space's key is a number: its modifiers with 1 through 9, one per Space in order. It's
    /// stored with 1.
    public var takesNumber: Bool { self == .switchToSpace }

    /// The Tab Switcher's key goes back through the tabs with ⇧ added (Arc's ⌃⇧⇥), so it can't have ⇧
    /// itself. It's held: letting go of its other keys shows the tab chosen.
    public var takesShiftForBack: Bool { self == .tabSwitcher }

    public var defaultCombo: KeyCombo? {
        switch self {
        case .openCommandBar: .init("l", .command)
        case .newTab: .init("t", .command)
        case .back: .init("[", .command)
        case .forward: .init("]", .command)
        case .reload: .init("r", .command)
        case .reloadIgnoringCache: .init("r", [.command, .shift])
        case .find: .init("f", .command)
        case .findNext: .init("g", .command)
        case .findPrevious: .init("g", [.command, .shift])
        case .pasteAndGo: .init("v", [.command, .shift])
        // Arc's. Holding ⌘⇧ and dragging over the page captures too, with no key to bind.
        case .capture: .init("2", [.command, .shift])
        case .closeTab: .init("w", .command)
        case .reopenClosedTab: .init("t", [.command, .shift])
        case .pinTab: .init("d", .command)
        case .copyLink: .init("c", [.command, .shift])
        case .toggleSidebar: .init("s", .command)
        case .closeWindow: .init("w", [.command, .shift])
        case .switchToSpace: .init("1", .control)
        case .newSpace: .init("n", [.control, .shift])
        // Arc's.
        case .tabSwitcher: .init("tab", .control)
        case .duplicateTab, .copyRawURL, .editSpace: nil
        }
    }

    /// Every key press it answers to: nine for Switch to Space, two for the Tab Switcher (⇧ goes back),
    /// else its one.
    public func presses(of combo: KeyCombo) -> [KeyCombo] {
        if takesNumber { return (1...9).map { combo.with(key: "\($0)") } }
        if takesShiftForBack { return [combo, combo.shifted] }
        return [combo]
    }
}

private extension KeyCombo {
    /// For the defaults, which are known to be valid.
    init(_ key: String, _ modifiers: Modifiers) { self.init(key: key, modifiers: modifiers)! }
}

/// Which key each command has: its default unless the user gave it another or none.
public struct Keybindings: Hashable, Sendable, Codable {
    /// What the user made of a command: a key, or none (the default no longer works).
    public enum Change: Hashable, Sendable, Codable {
        case key(KeyCombo)
        case unbound
    }

    /// Only the commands the user changed, by `KeyCommand.rawValue`; an unknown name (from a later
    /// version) is kept and ignored. A change this version can't read (a later version's key) is dropped
    /// rather than losing all of them.
    public private(set) var changes: [String: Change]

    public init() { changes = [:] }

    public init(from decoder: any Decoder) throws {
        changes = try decoder.singleValueContainer().decode([String: Readable].self).compactMapValues(\.change)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(changes)
    }

    /// The key it answers to, or nil for none. Switch to Space's is the one for Space 1. A default is
    /// none while a key the user gave another command answers to any of its presses: a command added
    /// later, with a default someone had already given to something else, doesn't take it back.
    public func combo(for command: KeyCommand) -> KeyCombo? {
        switch changes[command.rawValue] {
        case .key(let combo): return combo
        case .unbound: return nil
        case nil:
            guard let combo = command.defaultCombo else { return nil }
            let presses = Set(command.presses(of: combo))
            let taken = changes.contains { name, change in
                guard case .key(let theirs) = change, let other = KeyCommand(rawValue: name), other != command else { return false }
                return !presses.isDisjoint(with: other.presses(of: theirs))
            }
            return taken ? nil : combo
        }
    }

    /// Switch to Space's key for the Space at `index` (0 is the first), or nil past the ninth or with none.
    public func spaceCombo(at index: Int) -> KeyCombo? {
        guard (0..<9).contains(index), let combo = combo(for: .switchToSpace) else { return nil }
        return combo.with(key: "\(index + 1)")
    }

    /// As the Settings page shows it: "⇧⌘P", "⌃1 … ⌃9" for Switch to Space, "⌃⇥ / ⌃⇧⇥" for the Tab
    /// Switcher; nil for none.
    public func symbols(for command: KeyCommand) -> String? {
        guard let combo = combo(for: command) else { return nil }
        if command.takesNumber { return "\(combo.symbols) … \(combo.with(key: "9").symbols)" }
        if command.takesShiftForBack { return "\(combo.symbols) / \(combo.shifted.symbols)" }
        return combo.symbols
    }

    /// The user gave it a key, or none, in place of its default.
    public func isChanged(_ command: KeyCommand) -> Bool { changes[command.rawValue] != nil }

    public var hasChanges: Bool { KeyCommand.allCases.contains(where: isChanged) }

    /// The command a key press is, if any.
    public func command(for press: KeyCombo) -> KeyCommand? {
        KeyCommand.allCases.first { command in combo(for: command).map { command.presses(of: $0).contains(press) } ?? false }
    }

    /// Gives `command` the key, or none (nil). Whatever had any of its presses loses its key: those
    /// commands are returned, so the page can say why they have none now. Giving a command its
    /// default clears its change.
    @discardableResult
    public mutating func bind(_ command: KeyCommand, to combo: KeyCombo?) -> [KeyCommand] {
        let combo = command.takesNumber ? combo?.with(key: "1") : combo
        var displaced: [KeyCommand] = []
        if let combo {
            let presses = Set(command.presses(of: combo))
            for other in KeyCommand.allCases where other != command {
                guard let theirs = self.combo(for: other), !presses.isDisjoint(with: other.presses(of: theirs)) else { continue }
                changes[other.rawValue] = other.defaultCombo == nil ? nil : .unbound
                displaced.append(other)
            }
        }
        changes[command.rawValue] = combo == command.defaultCombo ? nil : combo.map(Change.key) ?? .unbound
        return displaced
    }

    /// Back to its default key, taking it from whichever command has it now.
    @discardableResult
    public mutating func reset(_ command: KeyCommand) -> [KeyCommand] {
        bind(command, to: command.defaultCombo)
    }

    public mutating func resetAll() { changes = [:] }

    /// Why a key can't be given to the command, or nil if it can. A key must have ⌘ or ⌃ (others are
    /// typing), and can't be one macOS keeps or that pages and text fields need.
    public static func refusal(of combo: KeyCombo, for command: KeyCommand) -> String? {
        if command.takesNumber, combo.number == nil {
            return "Use a number, as in ⌃1: the key for Space 2 is then ⌃2, and so on."
        }
        guard !combo.modifiers.isDisjoint(with: [.command, .control]) else {
            return "Use ⌘ or ⌃ in a shortcut, so it isn't typing."
        }
        if command.takesShiftForBack, combo.modifiers.contains(.shift) {
            return "Use a shortcut without ⇧: with ⇧ it goes back through the tabs."
        }
        for press in command.presses(of: combo) {
            if let use = reserved[press] { return "\(press.symbols) is \(use)." }
        }
        return nil
    }

    /// A change, or nil if it can't be read.
    private struct Readable: Decodable {
        let change: Change?
        init(from decoder: any Decoder) throws { change = try? Change(from: decoder) }
    }

    /// Keys macOS keeps for itself, the editing keys pages and text fields need, and the command bar's own.
    static let reserved: [KeyCombo: String] = {
        var keys = named
        for arrow in ["up", "down", "left", "right"] {
            keys[.init(arrow, .command)] = "a text-editing key"
            keys[.init(arrow, [.command, .shift])] = "a text-editing key"
        }
        keys[.init("left", .control)] = "macOS's key for the Space to the left"
        keys[.init("right", .control)] = "macOS's key for the Space to the right"
        keys[.init("up", .control)] = "Mission Control"
        keys[.init("down", .control)] = "App Exposé"
        // Cocoa's Emacs keys, in every text field.
        for letter in ["a", "b", "d", "e", "f", "h", "k", "l", "n", "o", "p", "t", "v", "y"] {
            keys[.init(letter, .control)] = "a text-editing key"
        }
        return keys
    }()

    private static let named: [KeyCombo: String] = [
        .init("q", .command): "Quit",
        .init("h", .command): "Hide Cormorant",
        .init("h", [.command, .option]): "Hide Others",
        .init("m", .command): "Minimize",
        .init(",", .command): "Settings",
        .init("`", .command): "macOS's key for the next window",
        .init("tab", .command): "macOS's app switcher",
        .init("space", .command): "Spotlight",
        .init("space", .control): "macOS's key for the next input source",
        .init("c", .command): "Copy",
        .init("x", .command): "Cut",
        .init("v", .command): "Paste",
        .init("z", .command): "Undo",
        .init("z", [.command, .shift]): "Redo",
        .init("a", .command): "Select All",
        .init(".", .command): "Cancel in dialogs",
        .init("3", [.command, .shift]): "macOS's screenshot key",
        .init("4", [.command, .shift]): "macOS's screenshot key",
        .init("5", [.command, .shift]): "macOS's screenshot key",
        .init("q", [.command, .control]): "Lock Screen",
        .init("q", [.command, .shift]): "Log Out",
        .init("d", [.command, .option]): "macOS's key to show or hide the Dock",
        .init("/", [.command, .shift]): "the Help menu's search",
        .init("return", .command): "the command bar's key for a background tab",
        .init("v", [.command, .option, .shift]): "Paste and Match Style",
        .init("f", [.command, .control]): "Enter Full Screen",
        .init("space", [.command, .control]): "Emoji & Symbols",
    ]
}
