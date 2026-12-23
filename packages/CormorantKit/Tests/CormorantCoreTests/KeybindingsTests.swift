import Foundation
import Testing
@testable import CormorantCore

@Suite struct KeybindingsTests {
    private func combo(_ key: String, _ modifiers: KeyCombo.Modifiers) -> KeyCombo {
        KeyCombo(key: key, modifiers: modifiers)!
    }

    @Test func defaultsNeverShareAKeyAndAreAllAllowed() {
        var seen: [KeyCombo: KeyCommand] = [:]
        for command in KeyCommand.allCases {
            guard let key = command.defaultCombo else { continue }
            #expect(Keybindings.refusal(of: key, for: command) == nil, "\(command)")
            for press in command.presses(of: key) {
                #expect(seen[press] == nil, "\(command) and \(String(describing: seen[press])) share \(press.symbols)")
                seen[press] = command
            }
        }
    }

    @Test func aBindingReplacesTheDefault() {
        var keys = Keybindings()
        #expect(keys.command(for: combo("l", .command)) == .openCommandBar)
        keys.bind(.openCommandBar, to: combo("p", [.command, .shift]))
        #expect(keys.combo(for: .openCommandBar) == combo("p", [.command, .shift]))
        #expect(keys.command(for: combo("p", [.command, .shift])) == .openCommandBar)
        // ⌘L no longer does anything.
        #expect(keys.command(for: combo("l", .command)) == nil)
        #expect(keys.isChanged(.openCommandBar))
    }

    @Test func takingAnothersKeyLeavesItWithNone() {
        var keys = Keybindings()
        let displaced = keys.bind(.newSpace, to: combo("d", .command))
        #expect(displaced == [.pinTab])
        #expect(keys.combo(for: .pinTab) == nil)
        #expect(keys.isChanged(.pinTab))
        #expect(keys.command(for: combo("d", .command)) == .newSpace)
    }

    @Test func resetTakesTheDefaultBackFromWhoeverHasIt() {
        var keys = Keybindings()
        keys.bind(.newSpace, to: combo("d", .command))
        let displaced = keys.reset(.pinTab)
        #expect(displaced == [.newSpace])
        #expect(keys.combo(for: .pinTab) == combo("d", .command))
        #expect(!keys.isChanged(.pinTab))
        // New Space's default is ⌃⇧N, so taking ⌘D from it leaves it with none, as a change.
        #expect(keys.combo(for: .newSpace) == nil)
        #expect(keys.isChanged(.newSpace))
    }

    @Test func aCommandWithNoDefaultLosingItsKeyIsBackToItsDefault() {
        var keys = Keybindings()
        keys.bind(.editSpace, to: combo("e", [.command, .shift]))
        #expect(keys.isChanged(.editSpace))
        keys.bind(.find, to: combo("e", [.command, .shift]))
        #expect(keys.combo(for: .editSpace) == nil)
        #expect(!keys.isChanged(.editSpace))
    }

    @Test func givingTheDefaultClearsTheChange() {
        var keys = Keybindings()
        keys.bind(.reload, to: nil)
        #expect(keys.combo(for: .reload) == nil)
        #expect(keys.command(for: combo("r", .command)) == nil)
        keys.bind(.reload, to: combo("r", .command))
        #expect(!keys.isChanged(.reload))
        #expect(!keys.hasChanges)
    }

    @Test func switchToSpaceTakesNineNumbers() {
        var keys = Keybindings()
        #expect(keys.spaceCombo(at: 2) == combo("3", .control))
        #expect(keys.spaceCombo(at: 9) == nil)
        #expect(keys.command(for: combo("7", .control)) == .switchToSpace)
        // Whichever number was pressed while recording, it's stored as 1.
        keys.bind(.switchToSpace, to: combo("4", .command))
        #expect(keys.combo(for: .switchToSpace) == combo("1", .command))
        #expect(keys.spaceCombo(at: 0) == combo("1", .command))
        #expect(keys.command(for: combo("7", .control)) == nil)
        // Another command taking one of the nine takes all of them.
        let displaced = keys.bind(.newTab, to: combo("5", .command))
        #expect(displaced == [.switchToSpace])
        #expect(keys.spaceCombo(at: 0) == nil)
    }

    @Test func switchToSpaceTakingNumbersFromOthers() {
        var keys = Keybindings()
        keys.bind(.reload, to: combo("3", .command))
        let displaced = keys.bind(.switchToSpace, to: combo("1", .command))
        #expect(displaced == [.reload])
    }

    @Test func refusals() {
        #expect(Keybindings.refusal(of: combo("p", []), for: .newTab) != nil)
        #expect(Keybindings.refusal(of: combo("p", [.shift, .option]), for: .newTab) != nil)
        #expect(Keybindings.refusal(of: combo("q", .command), for: .newTab) == "⌘Q is Quit.")
        #expect(Keybindings.refusal(of: combo("c", .command), for: .copyLink) == "⌘C is Copy.")
        #expect(Keybindings.refusal(of: combo("p", [.command, .shift]), for: .openCommandBar) == nil)
        #expect(Keybindings.refusal(of: combo("j", .control), for: .newTab) == nil)
        #expect(Keybindings.refusal(of: combo("k", .control), for: .switchToSpace) != nil)
        #expect(Keybindings.refusal(of: combo("2", [.command, .option]), for: .switchToSpace) == nil)
        #expect(Keybindings.refusal(of: combo("left", .command), for: .back) != nil)
        #expect(Keybindings.refusal(of: combo("left", [.command, .option]), for: .back) == nil)
        #expect(Keybindings.refusal(of: combo("e", .control), for: .newTab) != nil)
        #expect(Keybindings.refusal(of: combo("return", .command), for: .newTab) != nil)
        // ⇧⌘3 is a screenshot, so ⇧⌘ can't switch Spaces.
        #expect(Keybindings.refusal(of: combo("1", [.command, .shift]), for: .switchToSpace) != nil)
    }

    @Test func theTabSwitcherGoesBackWithShift() {
        var keys = Keybindings()
        #expect(keys.command(for: combo("tab", .control)) == .tabSwitcher)
        #expect(keys.command(for: combo("tab", [.control, .shift])) == .tabSwitcher)
        #expect(keys.symbols(for: .tabSwitcher) == "⌃⇥ / ⌃⇧⇥")
        // ⇧ is going back, so a key with it can't be the switcher's.
        #expect(Keybindings.refusal(of: combo("tab", [.control, .shift]), for: .tabSwitcher) != nil)
        #expect(Keybindings.refusal(of: combo("tab", [.control, .option]), for: .tabSwitcher) == nil)
        // A key that's its going back is taken from it too.
        let displaced = keys.bind(.newTab, to: combo("tab", [.control, .shift]))
        #expect(displaced == [.tabSwitcher])
        #expect(keys.combo(for: .tabSwitcher) == nil)
        keys.bind(.tabSwitcher, to: combo("j", [.command, .option]))
        #expect(keys.command(for: combo("j", [.command, .option, .shift])) == .tabSwitcher)
    }

    @Test func aNewDefaultDoesntTakeAKeyAlreadyGivenToAnother() throws {
        // Saved before the Tab Switcher had ⌃⇥ (or ⌃⇧⇥) as its default.
        let saved = #"{"newTab":{"key":{"_0":{"key":"tab","modifiers":5}}}}"#
        let keys = try JSONDecoder().decode(Keybindings.self, from: Data(saved.utf8))
        #expect(keys.combo(for: .newTab) == combo("tab", [.control, .shift]))
        #expect(keys.command(for: combo("tab", [.control, .shift])) == .newTab)
        #expect(keys.combo(for: .tabSwitcher) == nil)
        #expect(keys.command(for: combo("tab", .control)) == nil)
    }

    @Test func invisibleKeysAreNoKeys() {
        #expect(KeyCombo(key: "\u{1b}", modifiers: .command) == nil)
        #expect(KeyCombo(key: "\u{7f}", modifiers: .command) == nil)
        #expect(KeyCombo(key: " ", modifiers: .command) == nil)
        #expect(KeyCombo(key: "ab", modifiers: .command) == nil)
        #expect(KeyCombo(key: "\u{F700}", modifiers: .command) == nil)
        #expect(KeyCombo(key: "P", modifiers: .command)?.key == "p")
    }

    @Test func symbols() {
        #expect(combo("p", [.command, .shift]).symbols == "⇧⌘P")
        #expect(combo("n", [.shift, .control]).symbols == "⌃⇧N")
        #expect(combo("up", [.command, .option]).symbols == "⌥⌘↑")
        #expect(combo("f5", .control).symbols == "⌃F5")
        #expect(combo("[", .command).symbols == "⌘[")
        var keys = Keybindings()
        #expect(keys.symbols(for: .switchToSpace) == "⌃1 … ⌃9")
        #expect(keys.symbols(for: .editSpace) == nil)
        keys.bind(.reload, to: nil)
        #expect(keys.symbols(for: .reload) == nil)
    }

    @Test func keptAsChangesOnlyAndReadBack() throws {
        var keys = Keybindings()
        keys.bind(.openCommandBar, to: combo("p", [.command, .shift]))
        keys.bind(.closeWindow, to: nil)
        let data = try JSONEncoder().encode(keys)
        let read = try JSONDecoder().decode(Keybindings.self, from: data)
        #expect(read == keys)
        #expect(read.changes.count == 2)
    }

    @Test func aChangeThisVersionCantReadIsDroppedNotTheRest() throws {
        let json = #"{"newTab":{"key":{"_0":{"key":"pageup","modifiers":8}}},"reload":{"key":{"_0":{"key":"","modifiers":8}}},"find":{"later":{}},"back":{"unbound":{}}}"#
        let keys = try JSONDecoder().decode(Keybindings.self, from: Data(json.utf8))
        #expect(keys.changes.count == 1)
        #expect(keys.combo(for: .back) == nil)
        #expect(keys.combo(for: .newTab) == combo("t", .command))
    }

    @Test func aLaterVersionsCommandIsKeptAndIgnored() throws {
        let json = #"{"someLaterCommand":{"unbound":{}},"reload":{"unbound":{}}}"#
        let keys = try JSONDecoder().decode(Keybindings.self, from: Data(json.utf8))
        #expect(keys.combo(for: .reload) == nil)
        #expect(keys.changes.count == 2)
        #expect(keys.combo(for: .newTab) == combo("t", .command))
    }
}
