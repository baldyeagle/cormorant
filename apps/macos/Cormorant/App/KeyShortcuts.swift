import AppKit
import CormorantCore
import SwiftUI

extension Keybindings {
    /// The menu item's key, or none.
    func shortcut(_ command: KeyCommand) -> KeyboardShortcut? { combo(for: command)?.keyboardShortcut }

    /// Switch to Space's key for the Space at `index` (0 is the first).
    func spaceShortcut(at index: Int) -> KeyboardShortcut? { spaceCombo(at: index)?.keyboardShortcut }
}

extension KeyCombo {
    /// What a key press is, or nil for one that can't be a shortcut (Escape, Delete, a modifier alone).
    /// The key is the one typed with ⌘ held, unshifted: with ⌘ some layouts (Dvorak – QWERTY ⌘) type
    /// another layout's keys, and that's what the menus match.
    init?(_ event: NSEvent) {
        let flags = event.modifierFlags
        let modifiers = Modifiers(flags)
        if let named = Self.names[event.keyCode] {
            self.init(key: named, modifiers: modifiers)
        } else {
            guard let typed = event.characters(byApplyingModifiers: flags.intersection(.command)) else { return nil }
            self.init(key: typed, modifiers: modifiers)
        }
    }

    /// Keys by key code that type no character, as `namedKeys` names them.
    private static let names: [UInt16: String] = [
        126: "up", 125: "down", 123: "left", 124: "right", 36: "return", 48: "tab", 49: "space",
        122: "f1", 120: "f2", 99: "f3", 118: "f4", 96: "f5", 97: "f6", 98: "f7", 100: "f8", 101: "f9",
        109: "f10", 103: "f11", 111: "f12",
    ]

    /// Nil only for a key that isn't one character, which `KeyCombo` doesn't let in.
    var keyboardShortcut: KeyboardShortcut? {
        let named: KeyEquivalent? = switch key {
        case "up": .upArrow
        case "down": .downArrow
        case "left": .leftArrow
        case "right": .rightArrow
        case "return": .return
        case "tab": .tab
        case "space": .space
        default:
            if key.hasPrefix("f"), let number = Int(key.dropFirst()), let scalar = UnicodeScalar(NSF1FunctionKey + number - 1) {
                KeyEquivalent(Character(scalar))
            } else if key.count == 1, let character = key.first {
                KeyEquivalent(character)
            } else {
                nil
            }
        }
        guard let equivalent = named else { return nil }
        var eventModifiers: EventModifiers = []
        if modifiers.contains(.control) { eventModifiers.insert(.control) }
        if modifiers.contains(.option) { eventModifiers.insert(.option) }
        if modifiers.contains(.shift) { eventModifiers.insert(.shift) }
        if modifiers.contains(.command) { eventModifiers.insert(.command) }
        return KeyboardShortcut(equivalent, modifiers: eventModifiers)
    }
}

/// While Settings › Shortcuts records a key, every key goes to it, Open Command Bar's too.
enum ShortcutRecording {
    static var isActive = false
}
