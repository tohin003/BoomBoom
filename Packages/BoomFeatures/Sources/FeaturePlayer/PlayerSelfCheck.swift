import BoomModels
import Foundation
#if os(macOS)
import AppKit
#endif

/// Checks of what the player's tabs fetch (`PlayerExtras`): two views showing the same song's lyrics, as the Mac's
/// side panel and Now Playing do, and one, as the iPhone's player does. `swift test` in this package runs them.
public enum PlayerSelfCheck {
    /// One line per check, starting with "PASS" or "FAIL". Takes about a second.
    @MainActor
    public static func run() async -> [String] {
        var report: [String] = []
        func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
            report.append((condition ? "PASS " : "FAIL ") + name + (condition ? "" : " (\(detail()))"))
        }
        func shown(_ extras: PlayerExtras, _ song: String) -> String {
            switch extras.lyrics(for: song) {
            case .loading: "loading"
            case .loaded(let lyrics): "loaded " + (lyrics?.lines.first?.text ?? "none")
            case .failed: "failed"
            }
        }
        /// A fetch that takes `milliseconds`, counting its starts, its cancellations and its answers.
        @MainActor final class Fetcher {
            var started = 0, cancelled = 0, answered = 0
            var fails = false
            func fetch(_ song: String, milliseconds: Int = 150) -> @MainActor () async throws -> Lyrics? {
                { @MainActor in
                    self.started += 1
                    do {
                        try await Task.sleep(for: .milliseconds(milliseconds))
                    } catch {
                        self.cancelled += 1
                        throw error
                    }
                    self.answered += 1
                    if self.fails { throw URLError(.notConnectedToInternet) }
                    return Lyrics(lines: [.init(text: song)])
                }
            }
        }
        func pause(_ milliseconds: Int) async {
            try? await Task.sleep(for: .milliseconds(milliseconds))
        }

        // 1. Two views ask for one song; the one that asked last goes away. The other still gets the lyrics.
        for leaving in ["later", "earlier"] {
            let extras = PlayerExtras(), fetcher = Fetcher()
            let first = Task { await extras.loadLyrics(song: "a", fetch: fetcher.fetch("a")) }
            await pause(20)
            let second = Task { await extras.loadLyrics(song: "a", fetch: fetcher.fetch("a")) }
            await pause(20)
            (leaving == "later" ? second : first).cancel()
            await (leaving == "later" ? first : second).value
            check("two views: the \(leaving) one leaving keeps the other's lyrics",
                  shown(extras, "a") == "loaded a", shown(extras, "a"))
            check("two views: one request for both (\(leaving) leaves)", fetcher.started == 1, "\(fetcher.started) requests")
        }

        // 2. The only view goes away: its request is called off, and the next look asks again.
        do {
            let extras = PlayerExtras(), fetcher = Fetcher()
            let only = Task { await extras.loadLyrics(song: "a", fetch: fetcher.fetch("a")) }
            await pause(30)
            only.cancel()
            await only.value
            await pause(30)
            check("one view: leaving calls its request off", fetcher.cancelled == 1 && fetcher.answered == 0,
                  "cancelled \(fetcher.cancelled), answered \(fetcher.answered)")
            check("one view: still loading after it left", shown(extras, "a") == "loading", shown(extras, "a"))
            await extras.loadLyrics(song: "a", fetch: fetcher.fetch("a"))
            check("one view: the next look asks again and shows the lyrics",
                  fetcher.started == 2 && shown(extras, "a") == "loaded a", "\(fetcher.started) requests, \(shown(extras, "a"))")
        }

        // 3. The song changes while its lyrics load: the old answer never shows for the new song.
        do {
            let extras = PlayerExtras(), fetcher = Fetcher()
            let old = Task { await extras.loadLyrics(song: "a", fetch: fetcher.fetch("a", milliseconds: 300)) }
            await pause(20)
            await extras.loadLyrics(song: "b", fetch: fetcher.fetch("b", milliseconds: 20))
            await old.value
            check("new song: shows its own lyrics", shown(extras, "b") == "loaded b", shown(extras, "b"))
            check("new song: the old song's request is called off", fetcher.cancelled == 1, "cancelled \(fetcher.cancelled)")
        }

        // 4. A failure shows as failed; "Try again" asks once more and shows the lyrics. Lyrics already here are kept.
        do {
            let extras = PlayerExtras(), fetcher = Fetcher()
            fetcher.fails = true
            await extras.loadLyrics(song: "a", fetch: fetcher.fetch("a", milliseconds: 10))
            check("failure: shows as failed", shown(extras, "a") == "failed", shown(extras, "a"))
            fetcher.fails = false
            await extras.loadLyrics(song: "a", fetch: fetcher.fetch("a", milliseconds: 10))
            check("failure: try again shows the lyrics", shown(extras, "a") == "loaded a", shown(extras, "a"))
            await extras.loadLyrics(song: "a", fetch: fetcher.fetch("a", milliseconds: 10))
            check("loaded: a later look does not ask again", fetcher.started == 2, "\(fetcher.started) requests")
        }

        // 5. An answer that comes while the iPhone's cover is still moving shows once it has stopped. Measured by the clock,
        // not by a pause: on a busy computer a pause can outlast the movement.
        do {
            let extras = PlayerExtras(), fetcher = Fetcher()
            let still = ContinuousClock.now + .milliseconds(300)
            extras.movesUntil = still
            await extras.loadLyrics(song: "a", fetch: fetcher.fetch("a", milliseconds: 10))
            check("cover moving: the answer waits", ContinuousClock.now >= still, "it showed too early")
            check("cover still: the answer shows", shown(extras, "a") == "loaded a", shown(extras, "a"))
        }
        #if os(macOS)
        // The Controls menu's keys that go to the text being typed in: Space alone and ⌘ with an arrow, nothing else.
        func key(_ characters: String, _ flags: NSEvent.ModifierFlags) -> NSEvent? {
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0)
        }
        let typed: [(String, String, NSEvent.ModifierFlags, Bool)] = [
            ("Space", " ", [], true), ("⌘→", "\u{F703}", [.command, .function, .numericPad], true),
            ("⌘←", "\u{F702}", .command, true), ("⌘↑", "\u{F700}", .command, true), ("⌘↓", "\u{F701}", .command, true),
            ("⇧Space", " ", .shift, false), ("→ alone", "\u{F703}", [], false), ("⌘⇧→", "\u{F703}", [.command, .shift], false),
            ("⌘C", "c", .command, false), ("a", "a", [], false),
        ]
        for (name, characters, flags, expected) in typed {
            let event = key(characters, flags)
            check("typing keys: \(name) \(expected ? "goes" : "does not go") to the text",
                  event.map(TypingKeys.isTypingKey) == expected)
        }
        #endif
        return report
    }
}
