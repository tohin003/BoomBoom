import BoomModels
import Foundation

/// What the listener chose to see where the cover is in the Mac's full Now Playing.
public enum VideoMode: String, Sendable, CaseIterable {
    case song
    case video
}

/// A video whose picture can stand where the cover of what is playing is.
public struct VideoSource: Equatable, Sendable {
    /// What is playing.
    public let songId: String
    /// Whose picture is shown: the same id for a music video, the linked video's for a song.
    public let videoId: String
    /// For a song: how its time maps onto its video's. Nil when what is playing is the video itself.
    public let version: VideoVersion?

    public init(songId: String, videoId: String, version: VideoVersion?) {
        self.songId = songId
        self.videoId = videoId
        self.version = version
    }

    /// The video of what is playing, or nil when it has none.
    public init?(_ song: Song) {
        switch song.kind {
        case .video:
            self.init(songId: song.videoId, videoId: song.videoId, version: nil)
        case .song:
            guard let version = song.videoVersion else { return nil }
            self.init(songId: song.videoId, videoId: version.videoId, version: version)
        case .episode:
            return nil
        }
    }

    /// Seconds into the video for a moment of what is playing; nil where the video has nothing for it.
    public func videoTime(at songTime: TimeInterval) -> TimeInterval? {
        guard let version else { return songTime }
        return version.videoTime(atSongTime: songTime)
    }
}

/// The video mode and the picture's life, in one value. It changes only in `after(_:in:)`.
public enum VideoState: Equatable, Sendable {
    /// The cover is shown. No picture is fetched, decoded or drawn.
    case song
    /// The video is chosen.
    case video(Picture)
    /// The picture just stopped being wanted (Song chosen, or no picture view left on screen). What is in hand of it
    /// is kept until `until`, neither fetched nor drawn, so that a quick way back shows it at once; then it is let go.
    /// `mode` is what the listener has chosen meanwhile.
    case resting(VideoMode, VideoSource, until: Date)

    public enum Picture: Equatable, Sendable {
        /// Nothing to show: what is playing has no video, or no picture view is on screen.
        case off
        /// The picture is being fetched and decoded. The cover stays until a picture for the sound's place is up.
        case gettingReady(VideoSource)
        /// The picture is on screen, in step with the sound.
        case showing(VideoSource)
        /// The picture could not be had for this source. The cover stays. The text is for the listener.
        case failed(VideoSource, String)
    }

    public enum Event: Equatable, Sendable {
        case chose(VideoMode)
        /// What is playing, or whether a picture view is on screen, changed. `Context` holds the new facts.
        case contextChanged
        /// Time went by (`Context.now`): a rest may be over.
        case timePassed
        case firstFrame(VideoSource)
        /// The sound went where no picture has arrived yet (a seek, a stall): the cover stands in until one has.
        case pictureMissing(VideoSource)
        case failed(VideoSource, String)
    }

    /// The facts the moves depend on.
    public struct Context: Equatable, Sendable {
        public var source: VideoSource?
        public var isOnScreen: Bool
        public var now: Date

        public init(source: VideoSource?, isOnScreen: Bool, now: Date = Date()) {
            self.source = source
            self.isOnScreen = isOnScreen
            self.now = now
        }
    }

    /// How long a picture no longer wanted is kept: a switch back within it shows the picture at once. At most the
    /// kept stretch of one video (`PictureTrack.keptBehind` plus `keptAhead`) is held meanwhile.
    public static let grace: TimeInterval = 30

    public var mode: VideoMode {
        switch self {
        case .song: .song
        case .video: .video
        case .resting(let mode, _, _): mode
        }
    }

    /// The source whose picture is wanted now: being got ready, or shown.
    public var wantedSource: VideoSource? {
        switch self {
        case .video(.gettingReady(let source)), .video(.showing(let source)): source
        default: nil
        }
    }

    /// The source whose picture is in hand: wanted, or resting.
    public var heldSource: VideoSource? {
        if case .resting(_, let source, _) = self { return source }
        return wantedSource
    }

    /// The allowed moves. A late word about a source that is no longer wanted changes nothing.
    public func after(_ event: Event, in context: Context) -> VideoState {
        switch (self, event) {
        case (.resting(_, let source, let until), .chose(.song)):
            return .resting(.song, source, until: until)
        case (_, .chose(.song)):
            return wantedSource.map { .resting(.song, $0, until: context.now + Self.grace) } ?? .song
        case (.song, .chose(.video)):
            return .video(Self.start(context))
        case (.resting(.song, let source, let until), .chose(.video)):
            // On Song no picture view is up: the picture rests on until one comes on screen.
            guard context.isOnScreen, let current = context.source else {
                return .resting(.video, source, until: until)
            }
            return .video(.gettingReady(current))
        case (.resting(let mode, let source, _), .contextChanged):
            if mode == .video, context.isOnScreen, let current = context.source { return .video(.gettingReady(current)) }
            // Another track's video: what is in hand is of no use.
            return context.source == source ? self : Self.rested(mode)
        case (.resting(let mode, _, let until), .timePassed):
            return context.now >= until ? Self.rested(mode) : self
        case (.song, _), (.video, .chose(.video)), (.video, .timePassed), (.resting, _):
            return self
        case (.video(let picture), .contextChanged):
            guard context.isOnScreen, let source = context.source else {
                // Off screen, the same track playing: the picture rests a while.
                guard let wanted = wantedSource, wanted == context.source else { return .video(.off) }
                return .resting(.video, wanted, until: context.now + Self.grace)
            }
            switch picture {
            case .gettingReady(let wanted) where wanted == source, .showing(let wanted) where wanted == source,
                 .failed(let wanted, _) where wanted == source:
                // A failed picture is not tried again until it leaves the screen and comes back.
                return self
            default:
                return .video(.gettingReady(source))
            }
        case (.video(.gettingReady(let wanted)), .firstFrame(let source)) where wanted == source:
            return .video(.showing(source))
        case (.video(.showing(let wanted)), .pictureMissing(let source)) where wanted == source:
            return .video(.gettingReady(source))
        case (.video(.gettingReady(let wanted)), .failed(let source, let message)) where wanted == source,
             (.video(.showing(let wanted)), .failed(let source, let message)) where wanted == source:
            return .video(.failed(source, message))
        case (.video, _):
            return self
        }
    }

    /// What a rest ends in: the choice stays, the picture goes.
    private static func rested(_ mode: VideoMode) -> VideoState {
        mode == .song ? .song : .video(.off)
    }

    private static func start(_ context: Context) -> Picture {
        guard context.isOnScreen, let source = context.source else { return .off }
        return .gettingReady(source)
    }
}
