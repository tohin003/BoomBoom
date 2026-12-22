#if os(macOS)
import AppKit
import BoomModels
import BoomPlayer
import SwiftUI

/// The Mac's player menus, like the Music app's. Controls: play or pause (Space), next (⌘→), previous (⌘←), louder
/// (⌘↑), quieter (⌘↓), shuffle, repeat, like, the sleep timer and the equaliser (⌥⌘E). View: the side panel's Up Next
/// and Lyrics, and Now Playing (⇧⌘F). The items
/// enable and tick themselves from the player. Add it to the app's scene: `.commands { PlayerCommands(...) }`.
///
/// While a text field is being typed in, these keys keep their usual meaning there (a space, the start or end of the
/// line or text) instead of controlling the player (`TypingKeys`).
public struct PlayerCommands: Commands {
    private let services: AppServices
    @Binding private var panel: NowPlayingPanel?
    @Binding private var isNowPlayingOpen: Bool
    private let openEqualizer: @MainActor () -> Void

    /// - Parameters:
    ///   - panel: The window's side panel, the same binding `MacPlayerBar` and `MacPlayerPanel` are given.
    ///   - isNowPlayingOpen: The full Now Playing, which covers the side panel while open.
    ///   - openEqualizer: Opens the equaliser's window.
    public init(
        services: AppServices, panel: Binding<NowPlayingPanel?>, isNowPlayingOpen: Binding<Bool>,
        openEqualizer: @escaping @MainActor () -> Void
    ) {
        self.services = services
        _panel = panel
        _isNowPlayingOpen = isNowPlayingOpen
        self.openEqualizer = openEqualizer
        TypingKeys.start()
    }

    public var body: some Commands {
        CommandGroup(before: .sidebar) {
            PlayerViewMenu(services: services, panel: $panel, isNowPlayingOpen: $isNowPlayingOpen)
        }
        CommandMenu("Controls") {
            PlayerControlsMenu(services: services, openEqualizer: openEqualizer)
        }
    }
}

/// The Controls menu's items. SwiftUI refreshes them only when the menu opens, so the items with a key stay enabled
/// (the player ignores what it cannot do): disabled at launch, before any song, their keys would do nothing until the
/// menu had been opened once.
struct PlayerControlsMenu: View {
    let services: AppServices
    let openEqualizer: @MainActor () -> Void

    /// How much one press of ⌘↑ or ⌘↓ changes the volume.
    static let volumeStep: Float = 0.1

    var body: some View {
        let player = services.player
        let hasSong = player.current != nil
        Button(player.isPlayingOrAboutTo ? "Pause" : "Play") { player.togglePlayPause() }
            .keyboardShortcut(.space, modifiers: [])
        Button("Next") { player.next() }
            .keyboardShortcut(.rightArrow)
        Button("Previous") { player.previous() }
            .keyboardShortcut(.leftArrow)

        Divider()

        Button("Increase Volume") { player.volume = Self.stepped(player.volume, by: 1) }
            .keyboardShortcut(.upArrow)
        Button("Decrease Volume") { player.volume = Self.stepped(player.volume, by: -1) }
            .keyboardShortcut(.downArrow)

        Divider()

        Toggle("Shuffle", isOn: Binding(get: { player.isShuffled }, set: { on in
            if on != player.isShuffled { player.toggleShuffle() }
        }))
        Picker("Repeat", selection: Binding(get: { player.repeatMode }, set: { player.setRepeatMode($0) })) {
            Text("Off").tag(RepeatMode.off)
            Text("This Song").tag(RepeatMode.forever)
            Text("Once More").tag(RepeatMode.once)
        }
        Toggle("Like", isOn: Binding(get: { player.likeStatus == .like }, set: { player.setLike($0 ? .like : .indifferent) }))
            .disabled(!hasSong || !services.session.isSignedIn)

        Divider()

        Menu("Sleep Timer") { SleepTimerMenuItems(player: player) }
            .disabled(!hasSong)
        Button("Equaliser…") { openEqualizer() }
            .keyboardShortcut("e", modifiers: [.command, .option])
    }

    /// The volume moved to the next mark of the step's grid up or down, so ten presses go from silent to full.
    static func stepped(_ volume: Float, by steps: Float) -> Float {
        let place = volume / volumeStep
        // A hair of slack, so a level already on a mark (0.3 is 2.9999...) moves one whole step.
        let mark = steps > 0 ? (place + 0.01).rounded(.down) : (place - 0.01).rounded(.up)
        return min(max((mark + steps) * volumeStep, 0), 1)
    }
}

/// The player's items of the View menu: what the window shows of the song.
struct PlayerViewMenu: View {
    let services: AppServices
    @Binding var panel: NowPlayingPanel?
    @Binding var isNowPlayingOpen: Bool

    var body: some View {
        Toggle("Lyrics", isOn: tab(.lyrics))
        Toggle("Up Next", isOn: tab(.upNext))
        Toggle("Now Playing", isOn: Binding(
            // With nothing playing there is nothing to open.
            get: { isNowPlayingOpen },
            set: { isNowPlayingOpen = $0 && services.player.current != nil }))
            .keyboardShortcut("f", modifiers: [.command, .shift])
        Divider()
    }

    /// The items act on the panel the listener can see. While Now Playing covers it, none is ticked, and choosing one
    /// closes Now Playing to show the panel on that tab.
    private func tab(_ tab: NowPlayingPanel) -> Binding<Bool> {
        Binding(get: { !isNowPlayingOpen && panel == tab }, set: { on in
            if isNowPlayingOpen {
                isNowPlayingOpen = false
                panel = tab
            } else {
                panel = on ? tab : (panel == tab ? nil : panel)
            }
        })
    }
}

/// The Controls menu's keys that also mean something in text: a space, and the start or end of the line or text.
/// A menu's keys reach the menu before a text field, so while text is being edited these go straight to it instead,
/// the normal way, through the input method (a Chinese or Japanese one picks a candidate with Space) and the
/// listener's key bindings. Anywhere else the menu has them.
@MainActor
enum TypingKeys {
    private static var monitor: Any?

    /// Starts watching the app's keys. Safe to call again.
    static func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { passToText(event) } ? nil : event
        }
    }

    /// Gives `event` to the text being typed in, if it is one of the keys; says whether it did.
    private static func passToText(_ event: NSEvent) -> Bool {
        guard isTypingKey(event), let text = editingText(in: event.window) else { return false }
        text.keyDown(with: event)
        return true
    }

    /// Space alone, or ⌘ with an arrow.
    static func isTypingKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch event.charactersIgnoringModifiers {
        case " ": return modifiers.isEmpty
        case String(KeyEquivalent.leftArrow.character), String(KeyEquivalent.rightArrow.character),
             String(KeyEquivalent.upArrow.character), String(KeyEquivalent.downArrow.character):
            return modifiers == .command
        default: return false
        }
    }

    /// The text view being typed in, in `window`: a text field's field editor or any editable text view.
    static func editingText(in window: NSWindow?) -> NSTextView? {
        guard let text = window?.firstResponder as? NSTextView, text.isEditable else { return nil }
        return text
    }
}
#endif
