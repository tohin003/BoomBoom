import Foundation

/// Everything the Dynamic Island and the Lock Screen show of the player, sent to the system as one small value.
/// The widget extension draws only from this: it has no player of its own.
public struct IslandState: Codable, Hashable, Sendable {
    public enum Position: Codable, Hashable, Sendable {
        /// Playing: the moment the song was at 0:00, so the island's clock and bar move by themselves.
        case running(since: Date)
        /// Standing still this many seconds into the song.
        case stopped(at: TimeInterval)
    }

    public enum Repeat: String, Codable, Hashable, Sendable {
        case off, all, one
    }

    public enum Sleep: Codable, Hashable, Sendable {
        /// Playback pauses at this moment.
        case at(Date)
        /// Playback pauses when the song ends.
        case endOfSong
    }

    public var title: String
    public var artist: String
    /// True when the play button should show "pause": playing, or about to.
    public var isPlaying: Bool
    public var position: Position
    /// The song's length in seconds, nil while unknown.
    public var duration: TimeInterval?
    public var isLiked: Bool
    public var isShuffled: Bool
    public var repeatMode: Repeat
    public var isEqualizerOn: Bool
    /// The selected preset's name, nil once the sound was changed by hand.
    public var presetName: String?
    public var sleep: Sleep?
    public var hasNext: Bool

    public init(
        title: String, artist: String, isPlaying: Bool, position: Position, duration: TimeInterval?,
        isLiked: Bool, isShuffled: Bool, repeatMode: Repeat, isEqualizerOn: Bool, presetName: String?,
        sleep: Sleep?, hasNext: Bool
    ) {
        self.title = title
        self.artist = artist
        self.isPlaying = isPlaying
        self.position = position
        self.duration = duration
        self.isLiked = isLiked
        self.isShuffled = isShuffled
        self.repeatMode = repeatMode
        self.isEqualizerOn = isEqualizerOn
        self.presetName = presetName
        self.sleep = sleep
        self.hasNext = hasNext
    }

    /// From 0:00 to the song's end while it plays and its length is known: what a self-running bar needs.
    public var runningSpan: ClosedRange<Date>? {
        guard case .running(let since) = position, let duration, duration > 0 else { return nil }
        return since...since.addingTimeInterval(duration)
    }

    /// Seconds into the song at `now`.
    public func elapsed(at now: Date) -> TimeInterval {
        switch position {
        case .running(let since): max(0, now.timeIntervalSince(since))
        case .stopped(let seconds): seconds
        }
    }

    /// 0...1 of the song played at `now`; 0 while the length is unknown.
    public func fraction(at now: Date) -> Double {
        guard let duration, duration > 0 else { return 0 }
        return min(1, max(0, elapsed(at: now) / duration))
    }

    /// When the island stops being believable if no update comes: shortly after the song's end while it plays (the
    /// next song's update may be refused in the background, or the app may be gone), an hour into a song of unknown
    /// length, a few minutes while it loads. Paused, it claims nothing that time can make untrue.
    public func staleDate(sentAt now: Date) -> Date? {
        guard isPlaying else { return nil }
        if let end = runningSpan?.upperBound { return max(end, now).addingTimeInterval(30) }
        if case .running = position { return now.addingTimeInterval(3600) }
        return now.addingTimeInterval(180)
    }

    /// What a stale island shows: no clock running and nothing claimed as playing, the time where it was last known.
    /// The sleep timer goes too: an app that is not heard from may not be there to keep it.
    public func stale(at now: Date) -> IslandState {
        var state = self
        state.isPlaying = false
        state.sleep = nil
        state.position = .stopped(at: duration.map { min(elapsed(at: now), $0) } ?? elapsed(at: now))
        return state
    }

    /// True when the island would show the same thing: a running clock that differs by under a second is the same
    /// clock (the player's position is sampled, so its start moment wobbles by a few milliseconds every tick).
    public func looksLike(_ other: IslandState) -> Bool {
        var other = other
        if case .running(let mine) = position, case .running(let theirs) = other.position,
           abs(mine.timeIntervalSince(theirs)) < 1 {
            other.position = position
        }
        return self == other
    }
}

#if canImport(ActivityKit) && os(iOS)
import ActivityKit

/// The Live Activity of the song playing. Everything it shows changes, so it all lives in the content state.
public struct BoomIslandAttributes: ActivityAttributes {
    public typealias ContentState = IslandState

    public init() {}
}
#endif
