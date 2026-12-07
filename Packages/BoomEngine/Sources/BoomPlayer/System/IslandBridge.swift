import BoomIsland
import BoomModels
import Foundation

extension IslandState {
    /// The Live Activity has 4 KB for everything, counted in bytes: the texts are cut to these many UTF-8 bytes.
    static let titleBytes = 240
    static let artistBytes = 160
    static let presetBytes = 60

    /// What the island shows of the player at `now`, nil when no song is loaded.
    @MainActor
    public init?(player: PlayerStore, equalizer: EqualizerStore, now: Date) {
        guard let song = player.current else { return nil }
        let duration = player.clock.duration > 0 ? player.clock.duration : nil
        let seconds = player.clock.position
        let repeatMode: Repeat = switch player.repeatMode {
        case .off: .off
        case .all: .all
        case .one: .one
        }
        let sleep: Sleep? = switch player.sleepTimer {
        case .at(let date): .at(date)
        case .endOfSong: .endOfSong
        case nil: nil
        }
        let preset = equalizer.selectedPresetID.flatMap { id in equalizer.presets.first { $0.id == id } }
        self.init(
            title: song.title.prefix(utf8Bytes: Self.titleBytes),
            artist: song.artistLine.prefix(utf8Bytes: Self.artistBytes),
            isPlaying: player.isPlayingOrAboutTo,
            // Only a song really playing runs by itself; while it loads or buffers its time stands still.
            position: player.status == .playing ? .running(since: now.addingTimeInterval(-seconds)) : .stopped(at: seconds),
            duration: duration,
            isLiked: player.likeStatus == .like,
            isShuffled: player.isShuffled,
            repeatMode: repeatMode,
            isEqualizerOn: equalizer.settings.isEnabled,
            presetName: preset.map { $0.name.prefix(utf8Bytes: Self.presetBytes) },
            sleep: sleep,
            hasNext: player.hasNext)
    }
}

extension String {
    /// The longest run of whole characters from the start that fits in `limit` UTF-8 bytes.
    func prefix(utf8Bytes limit: Int) -> String {
        var used = 0
        var end = startIndex
        for index in indices {
            used += self[index].utf8.count
            guard used <= limit else { break }
            end = self.index(after: index)
        }
        return String(self[..<end])
    }
}

extension EqualizerStore {
    /// The preset the island's preset button moves to: the one after the selected preset among the listener's
    /// favourites, or among the built-in presets when none are starred. Nil while no preset is selected: the sound
    /// was tuned by hand, and moving on would overwrite it with no way back.
    public var nextQuickPreset: EqualizerPreset? {
        guard let selected = selectedPresetID, presets.contains(where: { $0.id == selected }) else { return nil }
        let favorites = favoritePresets
        let ring = favorites.isEmpty ? presets.filter(\.isBuiltIn) : favorites
        guard let index = ring.firstIndex(where: { $0.id == selected }) else { return ring.first }
        return ring[(index + 1) % ring.count]
    }
}

extension IslandCommand {
    /// Does what the island's button stands for.
    @MainActor
    public func run(player: PlayerStore, equalizer: EqualizerStore) {
        switch self {
        // The island may show something older than the truth, so each asks for what its button shows. Play, when not
        // playing, does what the toggle did: resume a paused song, try a failed one again.
        case .play: if !player.isPlayingOrAboutTo { player.togglePlayPause() }
        case .pause: if player.isPlayingOrAboutTo { player.pause() }
        case .previous: player.previous()
        case .next: player.next()
        case .like: player.setLike(player.likeStatus == .like ? .indifferent : .like)
        case .shuffle: player.toggleShuffle()
        case .repeatMode: player.cycleRepeatMode()
        case .equalizer: equalizer.setEnabled(!equalizer.settings.isEnabled)
        case .nextPreset: if let preset = equalizer.nextQuickPreset { equalizer.select(preset) }
        }
    }
}

/// Sends the island's state to the system one update at a time. A send is never started while another is in
/// flight; whatever is asked for meanwhile is folded into one more send, which reads the present state when it
/// starts, so the last update to go out is always the newest state.
@MainActor
public final class IslandOutbox {
    /// What the island really shows: what the last finished send reported, nil after an end or a refused start.
    public private(set) var shown: IslandState?
    private let present: @MainActor () -> IslandState?
    /// Shows a state (nil ends the island), starting the activity when allowed; reports what is now shown.
    private let deliver: @MainActor (IslandState?, _ mayStart: Bool) async -> IslandState?
    private var wanted: (mayStart: Bool, fresh: Bool)?
    private var isSending = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init(
        present: @escaping @MainActor () -> IslandState?,
        deliver: @escaping @MainActor (IslandState?, _ mayStart: Bool) async -> IslandState?
    ) {
        self.present = present
        self.deliver = deliver
    }

    /// Brings the island up to the present state and returns once that, or a newer one, has gone out. `fresh` sends
    /// even when it looks the same as what was sent (an update refused in the background is not known as refused).
    public func refresh(mayStart: Bool, fresh: Bool = false) async {
        if !isSending, !fresh, isShown(present()) { return }
        wanted = (mayStart || wanted?.mayStart == true, fresh || wanted?.fresh == true)
        guard !isSending else { return await withCheckedContinuation { waiting.append($0) } }
        isSending = true
        while let next = wanted {
            wanted = nil
            let state = present()
            if !next.fresh, isShown(state) { continue }
            shown = await deliver(state, next.mayStart)
        }
        isSending = false
        let done = waiting
        waiting = []
        for waiter in done { waiter.resume() }
    }

    private func isShown(_ state: IslandState?) -> Bool {
        guard let state, let shown else { return false }
        return shown.looksLike(state)
    }
}
