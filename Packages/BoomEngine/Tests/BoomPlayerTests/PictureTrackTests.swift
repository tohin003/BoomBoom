import BoomAudio
@testable import BoomPlayer
import Foundation
import Testing

/// What a picture holds over a long video, and what it does with times and lengths no real stream has.
@MainActor
@Suite struct PictureTrackTests {
    /// An hour-long video at 30 pictures a second, 30000 timeline units a second.
    private func longVideo() -> PictureTrack {
        let track = PictureTrack(videoId: "vvvvvvvvvvv")
        track.setTrack(VideoTrackInfo(timescale: 30_000, width: 16, height: 16, avcC: MP4.avcC, duration: 3600))
        return track
    }

    /// `seconds` of pictures from `second` on, a whole picture every two seconds.
    private func pictures(from second: Int, seconds: Int) -> [VideoSample] {
        (second * 30..<(second + seconds) * 30).map { frame in
            VideoSample(
                decodeTime: Int64(frame) * 1000, presentationOffset: 0, duration: 1000, isSync: frame % 60 == 0,
                data: Data([1]))
        }
    }

    @Test func aLongVideoArrivingWholeKeepsOnlyTheStretchAhead() {
        let track = longVideo()
        for second in stride(from: 0, to: 3600, by: 10) { track.append(pictures(from: second, seconds: 10)) }
        // The listener is at the start: two minutes ahead are kept, the other 58 are let go as they arrive.
        #expect(track.sampleCount <= Int(PictureTrack.keptAhead) * 30 + 1)
    }

    @Test func asTheListenerMovesOnWhatIsBehindIsLetGo() {
        let track = longVideo()
        var most = 0
        for second in stride(from: 0, to: 3600, by: 10) {
            track.setPlace(Double(second))
            track.append(pictures(from: second, seconds: 70))
            most = max(most, track.sampleCount)
            // Every picture kept can be decoded: the first one kept is a whole picture.
            #expect(track.samples.first?.isSync == true)
        }
        // 10 s behind (back to the whole picture before, at most 2 s more) and the stretch kept ahead.
        #expect(most <= Int(2 + PictureTrack.keptBehind + PictureTrack.keptAhead) * 30 + 1)
        // A jump lets go of everything that is not around the new place.
        track.setPlace(1000)
        #expect(track.sampleCount == 0)
        #expect(track.firstGap(within: PictureTrack.keptAhead) == 1000)
    }

    /// Once the stream's last segment has arrived, its end is known, also after the pictures there are let go: a jump
    /// back, or an end that arrived beyond the stretch kept ahead, still leaves what is missing to be fetched.
    @Test func theStreamsEndOutlivesItsLastPictures() {
        let back = longVideo()
        back.setDuration(213)
        back.setPlace(150)
        back.append(pictures(from: 140, seconds: 73))
        back.seal()
        back.setPlace(10)
        back.append(pictures(from: 10, seconds: 5))
        #expect(back.firstGap(within: PictureTrack.fetchedAhead) == 15)

        let ahead = longVideo()
        ahead.setDuration(213)
        ahead.setPlace(50)
        ahead.append(pictures(from: 50, seconds: 163))
        ahead.seal()
        ahead.setPlace(140)
        // Missing from where the kept stretch ended when the end arrived (its last picture, a frame long, is kept).
        let gap = ahead.firstGap(within: PictureTrack.fetchedAhead) ?? 0
        #expect(abs(gap - (50 + PictureTrack.keptAhead)) < 0.1)
    }

    @Test func absurdTimesAndLengthsNeitherTrapNorStay() {
        let track = longVideo()
        track.append([
            VideoSample(decodeTime: .max - 10, presentationOffset: 0, duration: 1000, isSync: true, data: Data([1])),
            VideoSample(decodeTime: 5, presentationOffset: 0, duration: .max, isSync: true, data: Data([1])),
            VideoSample(decodeTime: -5, presentationOffset: 0, duration: 1000, isSync: true, data: Data([1])),
        ])
        #expect(track.sampleCount == 0)
        for length in [1e300, -1e300, .infinity, .nan] {
            track.setDuration(length)
            track.setPlace(length)
            _ = track.firstGap(within: PictureTrack.keptAhead)
            _ = track.startIndex(at: length)
        }
        track.setDuration(3600)
        track.setPlace(0)
        #expect(track.firstGap(within: PictureTrack.keptAhead) == 0)
    }
}
