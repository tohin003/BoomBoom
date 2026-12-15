import BoomAudio
import Foundation
import Testing
@testable import BoomPlayer

/// What the broker fetches first when the Mac's video mode wants a picture: the fetch order of `mostUrgent()`, read
/// from what the broker asks of the page. Without the network.
@MainActor
@Suite struct CaptureOrderTests {
    private func expectAsked(_ rig: CaptureRig, _ expected: [String], sourceLocation: SourceLocation = #_sourceLocation) async {
        let asked = await rig.asked()
        #expect(asked == expected, sourceLocation: sourceLocation)
    }
    /// Fills a song's buffer as if `from..<to` seconds of its audio had arrived (48 kHz AAC, 1024 units a packet).
    private func fill(_ track: CapturedTrack, length: Double, from: Double = 0, to: Double? = nil) {
        let info = AudioTrackInfo(
            codec: .aac, timescale: 48_000, sampleRate: 48_000, channels: 2, magicCookie: Data(), defaultPacketDuration: 1024)
        track.buffer.setTrack(info, duration: length)
        let packets = Int(from * 48_000 / 1024)..<Int(((to ?? length) * 48_000 / 1024).rounded())
        track.buffer.append(packets.map { AudioPacket(decodeTime: Int64($0 * 1024), duration: 1024, data: Data([1])) })
    }

    /// A picture track with its header in, a whole picture a second, holding the seconds given.
    private func picture(_ videoId: String, length: Double, seconds: Range<Int>) -> PictureTrack {
        let track = PictureTrack(videoId: videoId)
        track.setTrack(VideoTrackInfo(timescale: 1000, width: 16, height: 16, avcC: MP4.avcC, duration: length))
        add(seconds, to: track)
        return track
    }

    private func add(_ seconds: Range<Int>, to track: PictureTrack) {
        track.append(seconds.map {
            VideoSample(decodeTime: Int64($0 * 1000), presentationOffset: 0, duration: 1000, isSync: true, data: Data([1]))
        })
    }

    /// One picture a second, from `seconds.lowerBound` on, as the page's player appends them.
    private func pictureFragment(_ seconds: Range<Int>) -> Data {
        MP4.fragment(base: UInt64(seconds.lowerBound * 1000), samples: seconds.map { _ in MP4.Sample(size: 4, duration: 1000, flags: 0) })
    }

    @Test func aPictureHoldsUpTheNextSongByNoMoreThanItsNextHalfMinute() async {
        let rig = CaptureRig()
        let broker = rig.broker
        let song = broker.track(for: "sssssssssss", purpose: .playing)
        await expectAsked(rig, ["held true", "load T1 sssssssssss"])
        fill(song, length: 200)
        _ = broker.track(for: "uuuuuuuuuuu", purpose: .upcoming)
        await expectAsked(rig, ["held true", "cancel T1", "load T2 uuuuuuuuuuu"])
        // The song's video: 35 s of picture ahead of the listener is in hand. The next song goes on.
        let video = picture("vvvvvvvvvvv", length: 300, seconds: 0..<35)
        broker.setPicture(video, at: 0)
        await expectAsked(rig, [])
        // Less than 20 s of picture ahead: the picture comes before the next song again, until 30 s are in hand.
        broker.setPicture(video, at: 16)
        await expectAsked(rig, ["held true", "cancel T2", "load T3 vvvvvvvvvvv {audio: false picture: 480}"])
        add(35..<46, to: video)
        broker.setPicture(video, at: 16)
        await expectAsked(rig, ["held true", "cancel T3", "load T4 uuuuuuuuuuu"])
    }

    /// Near a song's end the next song is needed within the half minute the picture's next stretch covers: its
    /// opening then comes before any picture (a song put next late, or a jump near the end).
    @Test func nearASongsEndTheNextSongsOpeningComesBeforeThePicture() async {
        let rig = CaptureRig()
        let broker = rig.broker
        let song = broker.track(for: "sssssssssss", purpose: .playing)
        await expectAsked(rig, ["held true", "load T1 sssssssssss"])
        fill(song, length: 200)
        broker.setPlayhead(180, for: "sssssssssss")
        let video = PictureTrack(videoId: "vvvvvvvvvvv")
        broker.setPicture(video, at: 180)
        _ = await rig.asked()
        // A song is put next with 20 s of this one left: its opening comes before the picture.
        let next = broker.track(for: "uuuuuuuuuuu", purpose: .upcoming)
        await expectAsked(rig, ["held true", "cancel T2", "load T3 uuuuuuuuuuu"])
        // Once its first half minute is in, the picture again.
        fill(next, length: 200, to: 31)
        broker.keepLater(only: [])
        await expectAsked(rig, ["held true", "cancel T3", "load T4 vvvvvvvvvvv {audio: false picture: 480}"])
    }

    @Test func choosingVideoDoesNotRestartTheSoundTheListenerNeedsSoon() async {
        let rig = CaptureRig()
        let broker = rig.broker
        // A music video plays; its first two seconds of sound have arrived.
        _ = broker.track(for: "mmmmmmmmmmm", purpose: .playing)
        await expectAsked(rig, ["held true", "load T1 mmmmmmmmmmm"])
        rig.player(1, "mmmmmmmmmmm", seconds: 200)
        rig.buffer(1, id: 1)
        rig.append(1, id: 1, MP4.audioHeader() + MP4.audioFragment(first: 0, count: 94))
        await expectAsked(rig, [])
        // The listener chooses Video: the fetch of the sound goes on as it is.
        let video = PictureTrack(videoId: "mmmmmmmmmmm")
        broker.setPicture(video, at: 0)
        await expectAsked(rig, [])
        // Once the sound is in, the picture is fetched on its own.
        rig.append(1, id: 1, MP4.audioFragment(first: 94, count: 9375 - 94))
        broker.keepLater(only: [])
        await expectAsked(rig, ["held true", "cancel T1", "load T2 mmmmmmmmmmm {audio: false picture: 480}"])
    }

    @Test func onlyThePictureAroundTheListenerIsFetched() async {
        let rig = CaptureRig()
        let broker = rig.broker
        // An hour-long video, the listener 1000 s in, nothing in hand.
        let video = PictureTrack(videoId: "vvvvvvvvvvv")
        broker.setPicture(video, at: 1000)
        await expectAsked(rig, ["held true", "load T1 vvvvvvvvvvv {audio: false picture: 480}"])
        rig.player(1, "vvvvvvvvvvv", seconds: 3600, wantsPicture: true)
        rig.buffer(1, id: 1, mime: "video/mp4; codecs=\"avc1.4d401e\"")
        rig.append(1, id: 1, MP4.videoHeader(seconds: 3600) + pictureFragment(1000..<1010))
        broker.keepLater(only: [])
        // The page is moved on to the first picture missing from the listener's place, not to the video's start.
        await expectAsked(rig, ["pump T1 1009.6"])
        // A minute ahead in hand: the fetch stops, rather than going on to the end or back to the start.
        rig.append(1, id: 1, pictureFragment(1010..<1061))
        rig.now += 1
        broker.keepLater(only: [])
        await expectAsked(rig, ["held false", "cancel T1"])
        #expect(video.sampleCount <= 71)
    }

    /// The page's player fetches only so far ahead of its own playhead. When it stops short of the minute ahead, it is
    /// moved on, also while the listener moves (which lets go of pictures behind, without anything new arriving).
    @Test func aPictureFetchThatStopsShortIsMovedOnWhileTheListenerMoves() async {
        let rig = CaptureRig()
        let broker = rig.broker
        let video = PictureTrack(videoId: "vvvvvvvvvvv")
        broker.setPicture(video, at: 100)
        await expectAsked(rig, ["held true", "load T1 vvvvvvvvvvv {audio: false picture: 480}"])
        rig.player(1, "vvvvvvvvvvv", seconds: 3600, wantsPicture: true)
        rig.buffer(1, id: 1, mime: "video/mp4; codecs=\"avc1.4d401e\"")
        rig.append(1, id: 1, MP4.videoHeader(seconds: 3600) + pictureFragment(90..<130))
        broker.keepLater(only: [])
        _ = await rig.asked()
        for place in [103.0, 106, 109] {
            rig.now += 1
            broker.setPicture(video, at: place)
            await expectAsked(rig, ["pump T1 129.6"])
        }
    }
}
