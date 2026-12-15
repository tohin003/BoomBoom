import BoomAudio
import Foundation
import Testing
@testable import BoomPlayer

/// A music video on Video is fetched as one: its sound and its picture together. Whatever becomes of the picture, the
/// sound goes on being driven: the page is moved to where the listener is, and got going again when it stalls.
@MainActor
@Suite struct CapturePictureFailureTests {
    private static let song = "mmmmmmmmmmm"
    private static let pictureMime = "video/mp4; codecs=\"avc1.4d401e\""
    /// Audio packets a second (AAC, 48 kHz, 1024 units a packet), rounded down.
    private static let packetsPerSecond = 46

    /// Each way the picture part of a fetch can fail.
    enum Failure: CaseIterable, CustomTestStringConvertible {
        /// The player has no H.264 picture for the video.
        case notOffered
        /// The picture's stream states another length than the video's: it is ignored.
        case wrongLength
        /// The picture's stream cannot be read (no H.264 track in it).
        case cannotBeRead
        /// The picture fails by itself (its format description cannot be made).
        case failsOnItsOwn
        /// The picture's buffer opens, but its header never comes.
        case headerNeverComes
        /// The page never opens a buffer for the picture.
        case noPictureBuffer

        var testDescription: String { "\(self)" }
    }

    /// A music video on Video: its sound and its picture asked for together, the sound's first two seconds in. The
    /// picture alone was asked for a moment before the song, so the fetch for both is the second job.
    private func fetchForBoth(offersPicture: Bool = true) async -> (CaptureRig, PictureTrack, CapturedTrack) {
        let rig = CaptureRig()
        let video = PictureTrack(videoId: Self.song)
        rig.broker.setPicture(video, at: 0)
        let song = rig.broker.track(for: Self.song, purpose: .playing)
        #expect(await rig.asked().last == "load T2 \(Self.song) {audio: true picture: 480}")
        rig.player(2, Self.song, seconds: 200, wantsPicture: true, offersPicture: offersPicture)
        rig.buffer(2, id: 1)
        rig.append(2, id: 1, MP4.audioHeader() + MP4.audioFragment(first: 0, count: 94))
        rig.now += 0.3
        _ = await rig.asked()
        return (rig, video, song)
    }

    /// The picture's header and its first two seconds, in a buffer of their own.
    private func pictureArrives(_ rig: CaptureRig, token: Int = 2, id: Int = 2) async {
        rig.buffer(token, id: id, mime: Self.pictureMime)
        rig.append(token, id: id, MP4.videoHeader(seconds: 200) + pictureFragment(0..<2))
        _ = await rig.asked()
    }

    /// Turns the video view off when its picture fails, as `VideoStore` does: the broker is told at once, from inside
    /// the failure.
    private func offWhenFailed(_ video: PictureTrack, _ rig: CaptureRig) {
        video.onUpdate = { [weak video, weak rig] in
            if video?.failure != nil { rig?.broker.setPicture(nil, at: 0) }
        }
    }

    private func expectAsked(_ rig: CaptureRig, _ expected: [String], sourceLocation: SourceLocation = #_sourceLocation) async {
        let asked = await rig.asked()
        #expect(asked == expected, sourceLocation: sourceLocation)
    }

    /// One picture a second, from `seconds.lowerBound` on.
    private func pictureFragment(_ seconds: Range<Int>) -> Data {
        MP4.fragment(base: UInt64(seconds.lowerBound * 1000), samples: seconds.map { _ in MP4.Sample(size: 4, duration: 1000, flags: 0) })
    }

    @Test(arguments: Failure.allCases)
    func theSoundIsStillDrivenAfterThePictureFails(_ failure: Failure) async {
        let (rig, video, _) = await fetchForBoth(offersPicture: failure != .notOffered)
        switch failure {
        case .notOffered, .noPictureBuffer:
            break
        case .wrongLength:
            rig.buffer(2, id: 2, mime: Self.pictureMime)
            rig.append(2, id: 2, MP4.videoHeader(seconds: 3600) + pictureFragment(0..<10))
        case .cannotBeRead:
            rig.buffer(2, id: 2, mime: Self.pictureMime)
            rig.append(2, id: 2, MP4.audioHeader())
        case .failsOnItsOwn:
            video.fail(PictureTrack.unavailable)
        case .headerNeverComes:
            rig.buffer(2, id: 2, mime: Self.pictureMime)
        }
        // The sound keeps arriving for 25 s, past the 20 s a picture's header is waited for.
        for step in 0..<5 {
            rig.append(2, id: 1, MP4.audioFragment(first: 94 + step * 5 * Self.packetsPerSecond, count: 5 * Self.packetsPerSecond))
            rig.now += 5
            _ = await rig.asked()
        }
        #expect(video.failure != nil)
        // The listener jumps far ahead: the page is moved there.
        rig.broker.setPlayhead(100, for: Self.song)
        await expectAsked(rig, ["pump T2 \(Double(4687 * 1024) / 48_000 - 0.4)"])
        // Nothing arrives for 9 s: the player is asked again, for the sound alone.
        rig.now += 9
        await expectAsked(rig, ["load T2 \(Self.song)"])
    }

    /// Leaving Video and coming back makes a new track for the same picture. The fetch holding the old track is not
    /// taken for one of the new: once the sound the listener needs soon is in, it is let go and the new track fetched.
    @Test func aNewTrackForTheSamePictureIsFetchedForItself() async throws {
        let (rig, old, _) = await fetchForBoth()
        rig.buffer(2, id: 2, mime: Self.pictureMime)
        rig.append(2, id: 2, MP4.videoHeader(seconds: 200) + pictureFragment(0..<2))
        _ = await rig.asked()
        #expect(old.sampleCount == 2)
        rig.broker.setPicture(nil, at: 0)
        let new = PictureTrack(videoId: Self.song)
        rig.broker.setPicture(new, at: 2)
        // The sound the listener needs within half a minute is fetched on as it is.
        await expectAsked(rig, [])
        rig.append(2, id: 1, MP4.audioFragment(first: 94, count: 40 * Self.packetsPerSecond))
        rig.now += 0.3
        let asked = await rig.asked()
        try #require(asked == ["held true", "cancel T2", "load T3 \(Self.song) {audio: true picture: 480}"])
        rig.player(3, Self.song, seconds: 200, wantsPicture: true)
        rig.buffer(3, id: 3, mime: Self.pictureMime)
        rig.append(3, id: 3, MP4.videoHeader(seconds: 200) + pictureFragment(0..<10))
        #expect(new.sampleCount == 10)
    }

    /// The page's player may choke on the picture. At the first stall of a fetch for both, the picture is given up
    /// and the sound asked for alone; then the usual steps follow, and the song is not failed meanwhile.
    @Test func aStallGivesUpThePictureAndAsksForTheSoundAlone() async {
        let (rig, video, _) = await fetchForBoth()
        rig.now += 9
        await expectAsked(rig, ["load T2 \(Self.song)"])
        #expect(video.failure != nil)
        rig.now += 15
        await expectAsked(rig, ["open https://music.youtube.com/watch?v=\(Self.song)"])
        rig.now += 10
        #expect(rig.broker.track(for: Self.song, purpose: .playing).failure == nil)
    }

    /// The same at a timeout: no buffer opens for a fetch for both, and the sound is asked for alone before the song's
    /// page is opened.
    @Test func aRequestNeverAnsweredAsksForTheSoundAlone() async {
        let rig = CaptureRig()
        let video = PictureTrack(videoId: Self.song)
        rig.broker.setPicture(video, at: 0)
        _ = rig.broker.track(for: Self.song, purpose: .playing)
        _ = await rig.asked()
        rig.now += 15
        await expectAsked(rig, ["load T2 \(Self.song)"])
        #expect(video.failure != nil)
        rig.now += 15
        await expectAsked(rig, ["open https://music.youtube.com/watch?v=\(Self.song)"])
    }

    /// The page turns to another song during a fetch for both and is asked again at once. When that brings a buffer
    /// with nothing in it, the picture is given up and the sound asked for alone before the song's page is opened;
    /// and when all fails, the song's failure lands once.
    @Test func afterThePageTurnedTheSoundIsAskedForAloneBeforeItsPageOpens() async {
        let (rig, video, song) = await fetchForBoth()
        offWhenFailed(video, rig)
        var updates = 0
        song.onUpdate = { updates += 1 }
        await pictureArrives(rig)
        rig.tab.post([
            "t": "player", "videoId": "zzzzzzzzzzz", "status": "OK", "seconds": 180, "isLive": false, "audio": [] as [Any],
        ])
        await expectAsked(rig, ["load T2 \(Self.song) {audio: true picture: 480}"])
        rig.buffer(2, id: 3)
        rig.now += 9
        await expectAsked(rig, ["load T2 \(Self.song)"])
        #expect(video.failure != nil)
        rig.now += 15
        await expectAsked(rig, ["open https://music.youtube.com/watch?v=\(Self.song)"])
        rig.now += 31
        let asked = await rig.asked()
        #expect(asked.filter { $0.hasPrefix("cancel") } == ["cancel T2"])
        #expect(song.failure != nil)
        #expect(updates == 1)
    }

    /// Telling a failure may set off a look again (the picture's failure turns the video view off). That look finds
    /// the job already let go: the song hears of its failure once, and the page is told to stop once.
    @Test func aFailureLandsOnce() async {
        let rig = CaptureRig()
        rig.tab.phase = .failed("offline")
        let video = PictureTrack(videoId: Self.song)
        offWhenFailed(video, rig)
        rig.broker.setPicture(video, at: 0)
        let song = rig.broker.track(for: Self.song, purpose: .playing)
        var updates = 0
        song.onUpdate = { updates += 1 }
        _ = await rig.asked()
        // The tab was loaded once more for the song; it is still failed at the next look.
        rig.now += 0.3
        let asked = await rig.asked()
        #expect(asked.filter { $0 == "cancel T2" }.count == 1)
        #expect(updates == 1)
        #expect(song.failure == "offline")
    }

    /// While the sound of the listener's next half minute is missing, a fetch for both is judged by its sound alone:
    /// pictures arriving do not hide its stall. Once that sound is in hand, pictures count too, so a fetch busy with
    /// them is not taken for a stalled one (and its picture is not given up for nothing).
    @Test(arguments: [false, true])
    func picturesCountOnlyOnceTheNearSoundIsInHand(_ nearSoundInHand: Bool) async {
        let (rig, video, _) = await fetchForBoth()
        if nearSoundInHand {
            rig.append(2, id: 1, MP4.audioFragment(first: 94, count: 40 * Self.packetsPerSecond))
        }
        await pictureArrives(rig)
        var asked: [String] = []
        for second in stride(from: 2, to: 12, by: 2) {
            rig.now += 2
            rig.append(2, id: 2, pictureFragment(second..<second + 2))
            asked += await rig.asked()
        }
        #expect(asked.contains("load T2 \(Self.song)") == !nearSoundInHand)
        #expect((video.failure != nil) == !nearSoundInHand)
    }

    /// A picture alone is never worth opening a page for: at its second stall it is given up, and the tab is left as
    /// it is.
    @Test func aPictureAloneNeverOpensAPage() async {
        let rig = CaptureRig()
        let video = PictureTrack(videoId: Self.song)
        rig.broker.setPicture(video, at: 0)
        #expect(await rig.asked().last == "load T1 \(Self.song) {audio: false picture: 480}")
        rig.player(1, Self.song, seconds: 200, wantsPicture: true)
        await pictureArrives(rig, token: 1, id: 1)
        rig.now += 0.3
        _ = await rig.asked()
        rig.now += 9
        await expectAsked(rig, ["load T1 \(Self.song) {audio: false picture: 480}"])
        rig.buffer(1, id: 2, mime: Self.pictureMime)
        rig.now += 9
        let asked = await rig.asked()
        #expect(!asked.contains { $0.hasPrefix("open") })
        #expect(asked.contains("cancel T1"))
        #expect(video.failure != nil)
    }

    /// A picture given up while its sound is fetched on: the page is told to stop passing its bytes on.
    @Test func aPictureGivenUpIsDroppedByThePage() async {
        let (rig, video, _) = await fetchForBoth()
        rig.buffer(2, id: 2, mime: Self.pictureMime)
        rig.append(2, id: 2, MP4.audioHeader())
        #expect(video.failure != nil)
        await expectAsked(rig, ["dropPicture T2"])
    }

    /// While the listener's next half minute of sound is missing, the page is aimed at the sound's gap, not at the
    /// picture's earlier one: here the sound is in hand to 20 s and no picture at all.
    @Test func theSoundsGapComesFirst() async {
        let (rig, _, _) = await fetchForBoth()
        rig.buffer(2, id: 2, mime: Self.pictureMime)
        rig.append(2, id: 2, MP4.videoHeader(seconds: 200))
        rig.append(2, id: 1, MP4.audioFragment(first: 94, count: 844))
        rig.now += 0.3
        _ = await rig.asked()
        rig.now += 1
        let pumps = await rig.asked().filter { $0.hasPrefix("pump") }
        #expect(pumps.first == "pump T2 \(Double(938 * 1024) / 48_000 - 0.4)")
    }

    /// A picture buffer the page announced before the picture was given up arrives late: it is ignored, and the job
    /// still waits for the sound's buffer on the usual steps (its page is opened 14 s on).
    @Test func aLateBufferForAGivenUpPictureIsIgnored() async {
        let rig = CaptureRig()
        rig.broker.setPicture(PictureTrack(videoId: Self.song), at: 0)
        _ = rig.broker.track(for: Self.song, purpose: .playing)
        _ = await rig.asked()
        rig.now += 15
        await expectAsked(rig, ["load T2 \(Self.song)"])
        rig.buffer(2, id: 1, mime: Self.pictureMime)
        rig.now += 15
        await expectAsked(rig, ["open https://music.youtube.com/watch?v=\(Self.song)"])
    }
}
