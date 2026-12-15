import BoomAudio
import BoomModels
import CoreMedia
import Foundation
import Testing
@testable import BoomPlayer

/// The Mac's Song / Video switch: the allowed moves of its one state value, and the picture track it reads.
@Suite struct VideoStateTests {
    private let video = VideoSource(songId: "mv", videoId: "mv", version: nil)
    private let linked = VideoSource(
        songId: "song", videoId: "clip",
        version: VideoVersion(videoId: "clip", segments: [.init(songStart: 0, videoStart: 9, duration: 120)]))
    private let seen = VideoState.Context(source: VideoSource(songId: "mv", videoId: "mv", version: nil), isOnScreen: true)

    @Test func choosingVideoGetsThePictureReadyOnlyWhenItCanBeSeen() {
        #expect(VideoState.song.after(.chose(.video), in: seen) == .video(.gettingReady(video)))
        let hidden = VideoState.Context(source: video, isOnScreen: false)
        #expect(VideoState.song.after(.chose(.video), in: hidden) == .video(.off))
        let none = VideoState.Context(source: nil, isOnScreen: true)
        #expect(VideoState.song.after(.chose(.video), in: none) == .video(.off))
    }

    @Test func choosingSongStopsEverything() {
        for state in [VideoState.video(.off), .video(.failed(video, "x"))] {
            #expect(state.after(.chose(.song), in: seen) == .song)
        }
        // A picture that was wanted rests for the grace, then goes.
        for state in [VideoState.video(.gettingReady(video)), .video(.showing(video))] {
            let resting = state.after(.chose(.song), in: seen)
            #expect(resting == .resting(.song, video, until: seen.now + VideoState.grace))
            #expect(resting.mode == .song && resting.wantedSource == nil && resting.heldSource == video)
        }
    }

    /// Each way a picture stops being wanted, and what is then held: a rest of `VideoState.grace` at most, and nothing
    /// once it is over.
    @Test func aPictureNoLongerWantedIsHeldOnlyForItsGrace() {
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        func at(_ seconds: TimeInterval, _ source: VideoSource? = video, onScreen: Bool = true) -> VideoState.Context {
            .init(source: source, isOnScreen: onScreen, now: start + seconds)
        }
        let showing = VideoState.video(.showing(video))
        let end = start + VideoState.grace

        // Song chosen.
        let chosen = showing.after(.chose(.song), in: at(0))
        #expect(chosen == .resting(.song, video, until: end))
        #expect(chosen.after(.timePassed, in: at(VideoState.grace - 1)) == chosen)
        #expect(chosen.after(.timePassed, in: at(VideoState.grace)) == .song)
        #expect(chosen.after(.chose(.video), in: at(5)) == .video(.gettingReady(video)))
        // On Song no picture view is up: choosing Video keeps the rest going until one comes on screen.
        let back = chosen.after(.chose(.video), in: at(5, onScreen: false))
        #expect(back == .resting(.video, video, until: end))
        #expect(back.after(.contextChanged, in: at(6)) == .video(.gettingReady(video)))
        #expect(chosen.after(.chose(.song), in: at(5)) == chosen)

        // Off screen (Now Playing closed, the window hidden).
        let away = showing.after(.contextChanged, in: at(0, onScreen: false))
        #expect(away == .resting(.video, video, until: end))
        #expect(away.mode == .video && away.heldSource == video)
        #expect(away.after(.timePassed, in: at(VideoState.grace, onScreen: false)) == .video(.off))
        #expect(away.after(.contextChanged, in: at(5)) == .video(.gettingReady(video)))
        #expect(away.after(.chose(.song), in: at(5)) == .resting(.song, video, until: end))

        // Another track while it rests, or while it is wanted: nothing of the old picture is held.
        #expect(chosen.after(.contextChanged, in: at(5, linked)) == .song)
        #expect(away.after(.contextChanged, in: at(5, linked, onScreen: false)) == .video(.off))
        #expect(away.after(.contextChanged, in: at(5, nil, onScreen: false)) == .video(.off))
        #expect(showing.after(.contextChanged, in: at(0, linked)).heldSource == linked)
        #expect(showing.after(.contextChanged, in: at(0, nil)).heldSource == nil)
        #expect(showing.after(.contextChanged, in: at(0, linked, onScreen: false)) == .video(.off))

        // A failure.
        #expect(showing.after(.failed(video, "gone"), in: at(0)).heldSource == nil)

        // Late words about the picture change nothing while it rests.
        #expect(chosen.after(.firstFrame(video), in: at(1)) == chosen)
        #expect(away.after(.pictureMissing(video), in: at(1)) == away)
    }

    @Test func onSongNothingButAChoiceMoves() {
        #expect(VideoState.song.after(.contextChanged, in: seen) == .song)
        #expect(VideoState.song.after(.firstFrame(video), in: seen) == .song)
        #expect(VideoState.song.after(.failed(video, "x"), in: seen) == .song)
    }

    @Test func thePictureShowsAtItsFirstFrame() {
        let ready = VideoState.video(.gettingReady(video))
        #expect(ready.after(.firstFrame(video), in: seen) == .video(.showing(video)))
        // A frame from a picture no longer wanted changes nothing.
        #expect(ready.after(.firstFrame(linked), in: seen) == ready)
        #expect(VideoState.video(.off).after(.firstFrame(video), in: seen) == .video(.off))
    }

    @Test func theCoverStandsInWhileThePictureForANewPlaceArrives() {
        let showing = VideoState.video(.showing(video))
        #expect(showing.after(.pictureMissing(video), in: seen) == .video(.gettingReady(video)))
        #expect(showing.after(.pictureMissing(linked), in: seen) == showing)
        #expect(VideoState.video(.gettingReady(video)).after(.pictureMissing(video), in: seen)
            == .video(.gettingReady(video)))
        #expect(VideoState.song.after(.pictureMissing(video), in: seen) == .song)
    }

    @Test func aFailureKeepsTheChoiceAndIsNotRetriedUntilThePictureComesBack() {
        let failed = VideoState.video(.showing(video)).after(.failed(video, "gone"), in: seen)
        #expect(failed == .video(.failed(video, "gone")))
        #expect(failed.after(.contextChanged, in: seen) == failed)
        let away = failed.after(.contextChanged, in: .init(source: video, isOnScreen: false))
        #expect(away == .video(.off))
        #expect(away.after(.contextChanged, in: seen) == .video(.gettingReady(video)))
        // A late failure of another source changes nothing.
        let ready = VideoState.video(.gettingReady(video))
        #expect(ready.after(.failed(linked, "x"), in: seen) == ready)
    }

    @Test func theNextTrackKeepsVideoAndTurnsOffWithoutOne() {
        let showing = VideoState.video(.showing(video))
        #expect(showing.after(.contextChanged, in: .init(source: linked, isOnScreen: true)) == .video(.gettingReady(linked)))
        #expect(showing.after(.contextChanged, in: .init(source: nil, isOnScreen: true)) == .video(.off))
        #expect(showing.after(.contextChanged, in: seen) == showing)
        #expect(showing.mode == .video && VideoState.video(.off).mode == .video && VideoState.song.mode == .song)
        #expect(showing.wantedSource == video && VideoState.video(.failed(video, "x")).wantedSource == nil)
    }

    @Test func sourcesComeFromVideosAndLinkedVersions() {
        var song = Song(videoId: "a", title: "A")
        #expect(VideoSource(song) == nil)
        song.videoVersion = VideoVersion(videoId: "b")
        #expect(VideoSource(song)?.videoId == "b")
        #expect(VideoSource(song)?.videoTime(at: 42) == 42)
        #expect(linked.videoTime(at: 10) == 19)
        #expect(linked.videoTime(at: 130) == nil)
        song.kind = .video
        #expect(VideoSource(song) == VideoSource(songId: "a", videoId: "a", version: nil))
        song.kind = .episode
        #expect(VideoSource(song) == nil)
    }

    @Test @MainActor func aPictureTrackFindsWhereToStartAndWhatIsMissing() throws {
        let track = PictureTrack(videoId: "clip")
        // Before its header, what is missing first is the listener's place.
        track.setPlace(12)
        #expect(track.firstGap(within: 30) == 12)
        track.setPlace(0.5)
        track.setTrack(VideoTrackInfo(timescale: 1000, width: 16, height: 16, avcC: MP4.avcC, leadIn: 0, duration: 10))
        try #require(track.format != nil)
        // Two seconds at 10 pictures a second, a whole picture every second; then a gap; then 6 s to 7 s.
        let frames = (0..<20).map { $0 } + (60..<70).map { $0 }
        track.append(frames.reversed().map {
            VideoSample(decodeTime: Int64($0 * 100), presentationOffset: 0, duration: 100, isSync: $0 % 10 == 0, data: Data([0, 0, 0, 1, 0x65]))
        })
        #expect(track.sampleCount == 30)
        #expect(track.startIndex(at: 1.55).map { track.samples[$0].decodeTime } == 1000)
        #expect(track.startIndex(at: 6.5).map { track.samples[$0].decodeTime } == 6000)
        #expect(track.startIndex(at: 4) == nil)
        #expect(track.firstGap(within: 60) == 2)
        // Only what lies ahead of the listener counts, and only as far as asked.
        #expect(track.firstGap(within: 1) == nil)
        track.setPlace(6.2)
        #expect(track.firstGap(within: 60) == 7)
        #expect(track.isMissing(within: 60))
        let buffer = try #require(track.sampleBuffer(track.samples[3], hidden: true))
        #expect(CMSampleBufferGetPresentationTimeStamp(buffer).seconds == 0.3)
    }
}
