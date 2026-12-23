import AppKit
import CormorantBrowser
import CormorantCore
import SwiftUI

/// Settings › Shortcuts, as Arc's: each menu command's key. Click one and type another; it replaces the
/// default, which then does nothing. Kept on this Mac only.
struct ShortcutsSettings: View {
    let settings: AppSettings
    @State private var editor: ShortcutEditor
    @State private var query = ""

    init(settings: AppSettings) {
        self.settings = settings
        _editor = State(initialValue: ShortcutEditor(settings: settings))
    }

    var body: some View {
        Form {
            // In the page, not the toolbar: a search field there makes the window's toolbar taller,
            // moving the sidebar down on this page alone.
            Section {
                ShortcutSearchField(query: $query)
            }
            ForEach(KeyCommand.Group.allCases, id: \.self) { group in
                let commands = group.commands.filter(matches)
                if !commands.isEmpty {
                    Section(group.title) {
                        ForEach(commands, id: \.self, content: row)
                    }
                }
            }
            Section {
                Button("Restore Defaults") { editor.resetAll() }
                    .disabled(!settings.keybindings.hasChanges)
            } footer: {
                Text("""
                    Click a shortcut, then type the new one: it replaces the default, which then does nothing. \
                    Esc stops; Delete leaves the command with none. A shortcut needs ⌘ or ⌃. Open Command Bar's and the \
                    Tab Switcher's shortcuts work on every page; the others let a page that uses the same keys have \
                    them first. The Tab Switcher goes back with ⇧ added.
                    """)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .onDisappear { editor.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in editor.stop() }
    }

    private func matches(_ command: KeyCommand) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        return command.title.localizedStandardContains(query) || command.group.title.localizedStandardContains(query)
            || settings.keybindings.symbols(for: command)?.localizedStandardContains(query) == true
    }

    private func row(_ command: KeyCommand) -> some View {
        let keys = settings.keybindings
        let isRecording = editor.recording == command
        let note = isRecording ? editor.refusal : editor.notes[command]?.text
        return VStack(alignment: .leading, spacing: 4) {
            LabeledContent(command.title) {
                HStack(spacing: 6) {
                    if keys.isChanged(command) {
                        Button { editor.reset(command) } label: {
                            Image(systemName: "arrow.uturn.backward")
                        }
                        .buttonStyle(.borderless)
                        .help("Back to \(Keybindings().symbols(for: command) ?? "none")")
                        .accessibilityLabel("Restore Default")
                    }
                    ShortcutField(
                        text: isRecording ? editor.heldText : keys.symbols(for: command) ?? "None",
                        look: isRecording ? .recording : keys.isChanged(command) ? .changed
                            : keys.combo(for: command) == nil ? .none : .standard
                    ) {
                        editor.record(command)
                    }
                    .accessibilityLabel("\(command.title) shortcut")
                    .accessibilityValue(keys.symbols(for: command) ?? "None")
                }
            }
            if let note {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(isRecording ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The page's search, as a row: a magnifying glass, the field, and a clear button once there's text.
/// Esc clears it.
private struct ShortcutSearchField: View {
    @Binding var query: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search shortcuts", text: $query, prompt: Text("Search shortcuts"))
                .textFieldStyle(.plain)
                .labelsHidden()
                .accessibilityAddTraits(.isSearchField)
                .onExitCommand { query = "" }
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Clear Search")
            }
        }
    }
}

/// A command's key as a pill; a click records another.
private struct ShortcutField: View {
    enum Look { case standard, changed, none, recording }

    let text: String
    let look: Look
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(foreground)
                .lineLimit(1)
                .frame(minWidth: 104)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(look == .recording ? AnyShapeStyle(Color.accentColor.opacity(0.08)) : AnyShapeStyle(.quaternary),
                            in: .rect(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(look == .recording ? Color.accentColor : .clear, lineWidth: 1.5)
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Then type a new shortcut")
    }

    private var foreground: AnyShapeStyle {
        switch look {
        case .standard: AnyShapeStyle(.primary)
        case .changed, .recording: AnyShapeStyle(Color.accentColor)
        case .none: AnyShapeStyle(.secondary)
        }
    }
}

/// Which command is recording a key, and what the page says about the last changes. While one records,
/// every key comes here first, before the menus and the command bar's key.
@Observable
final class ShortcutEditor {
    let settings: AppSettings
    private(set) var recording: KeyCommand?
    /// The modifiers held down while recording, shown as they're pressed.
    private(set) var held: KeyCombo.Modifiers = []
    /// Why the last key typed while recording can't be the command's.
    private(set) var refusal: String?
    /// Why a command has no key now: another (`by`) took it.
    private(set) var notes: [KeyCommand: (text: String, by: KeyCommand)] = [:]
    @ObservationIgnored private var monitor: Any?
    /// The command a click stopped recording, for a moment: a click on its own key stops it, rather
    /// than its mouse-up starting it again.
    @ObservationIgnored private var stoppedByClick: (command: KeyCommand, at: Date)?

    init(settings: AppSettings) { self.settings = settings }

    isolated deinit { if monitor != nil { stop() } }

    var heldText: String { held.isEmpty ? "Type a shortcut…" : held.symbols + "…" }

    func record(_ command: KeyCommand) {
        if let stopped = stoppedByClick, stopped.command == command, Date.now.timeIntervalSince(stopped.at) < 2 {
            stoppedByClick = nil
            return
        }
        stoppedByClick = nil
        stop()
        recording = command
        ShortcutRecording.isActive = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            let taken = MainActor.assumeIsolated { self?.handle(event) == true }
            return taken ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
        held = []
        refusal = nil
        ShortcutRecording.isActive = false
    }

    func reset(_ command: KeyCommand) {
        stop()
        change(command) { $0.reset(command) }
    }

    func resetAll() {
        stop()
        settings.keybindings.resetAll()
        notes = [:]
    }

    /// True for an event it took: no one else sees it.
    private func handle(_ event: NSEvent) -> Bool {
        guard let command = recording else { return false }
        switch event.type {
        case .leftMouseDown, .rightMouseDown:
            // A click elsewhere stops; on another key, that one records next.
            stoppedByClick = (command, .now)
            stop()
            return false
        case .flagsChanged:
            held = KeyCombo.Modifiers(event.modifierFlags)
            return false
        case .keyDown:
            let bare = event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift])
            if bare, event.keyCode == 53 { // Esc
                stop()
            } else if bare, event.keyCode == 51 || event.keyCode == 117 { // Delete, Forward Delete
                stop()
                change(command) { $0.bind(command, to: nil) }
            } else if !event.isARepeat {
                if let press = KeyCombo(event) {
                    if let why = Keybindings.refusal(of: press, for: command) {
                        refusal = why
                    } else {
                        stop()
                        change(command) { $0.bind(command, to: press) }
                    }
                } else if !held.isDisjoint(with: [.command, .control]) || !event.modifierFlags.isDisjoint(with: [.command, .control]) {
                    refusal = "That key can't be part of a shortcut."
                }
            }
            return true
        default:
            return false
        }
    }

    /// Makes the change, noting on each command it took a key from which key and where it went.
    private func change(_ command: KeyCommand, _ make: (inout Keybindings) -> [KeyCommand]) {
        let before = settings.keybindings
        let displaced = make(&settings.keybindings)
        // Notes about this command, or about a key it gave away and may not have now, are out of date.
        notes = notes.filter { $0.key != command && $0.value.by != command }
        guard let given = settings.keybindings.combo(for: command) else { return }
        let taken = Set(command.presses(of: given))
        for other in displaced {
            let theirs = before.combo(for: other).map(other.presses(of:)) ?? []
            let key = theirs.first(where: taken.contains) ?? given
            notes[other] = ("\(key.symbols) was \(other.title)'s. You gave it to \(command.title), so \(other.title) has none now.", command)
        }
    }
}

extension KeyCombo.Modifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        self.init()
        if flags.contains(.control) { insert(.control) }
        if flags.contains(.option) { insert(.option) }
        if flags.contains(.shift) { insert(.shift) }
        if flags.contains(.command) { insert(.command) }
    }
}
