import Foundation
import Testing
@testable import BoomPlayer

/// What the capture broker asks of the page, step by step, without the network.
@MainActor
@Suite struct CaptureDecisionTests {
    /// The iPhone as shipped: the same tab events, with no picture wanted, give exactly the decisions of the code
    /// before pictures existed. The expected lines were recorded from that code (the commit before the Mac's video
    /// mode, with only this harness's seam added).
    @Test func withoutAPictureTheDecisionsAreTheShippedOnes() async {
        let rig = CaptureRig()
        let broker = rig.broker
        var log: [String] = []
        func step(_ name: String) async { log += ["# " + name] + (await rig.asked()) }

        _ = broker.track(for: "aaaaaaaaaaa", purpose: .playing)
        await step("play a")
        rig.player(1, "aaaaaaaaaaa", seconds: 30)
        rig.buffer(1, id: 1)
        rig.append(1, id: 1, MP4.audioHeader() + MP4.audioFragment(first: 0, count: 94))
        rig.append(1, id: 1, MP4.audioFragment(first: 282, count: 1124))
        await step("audio 0-2 s and 6-30 s")
        broker.setPlayhead(10, for: "aaaaaaaaaaa")
        await step("listener at 10 s")
        // The page's player started over: a second buffer for the same song.
        rig.buffer(1, id: 2)
        broker.setPlayhead(20, for: "aaaaaaaaaaa")
        await step("second buffer, listener at 20 s")
        rig.append(1, id: 2, MP4.audioHeader() + MP4.audioFragment(first: 94, count: 188))
        _ = broker.track(for: "bbbbbbbbbbb", purpose: .upcoming)
        await step("a whole, b next")
        rig.player(2, "bbbbbbbbbbb", seconds: 30)
        rig.buffer(2, id: 3)
        rig.append(2, id: 3, MP4.audioHeader() + MP4.audioFragment(first: 0, count: 94))
        _ = broker.track(for: "bbbbbbbbbbb", purpose: .playing)
        await step("b plays")
        rig.now += 9
        broker.keepLater(only: [])
        await step("9 s without audio")
        rig.buffer(2, id: 4)
        rig.append(2, id: 4, MP4.audioHeader() + MP4.audioFragment(first: 94, count: 106))
        rig.now += 1
        broker.keepLater(only: [])
        await step("audio again")
        rig.end(2, id: 4)
        broker.clearUpcoming()
        await step("end of b")

        print("CAPTURE LOG\n" + log.joined(separator: "\n"))
        #expect(log == Self.shipped)
    }

    /// The paths the first test does not take, pinned the same way: a page without a player, a request the page
    /// never answers, a failed tab, a reload under a fetch, a stream without a header, a stall that ends in failure,
    /// the page turning to another song by itself, a stream of the wrong length, and the page starting a buffer over.
    @Test func theOtherPathsAreTheShippedOnes() async {
        var log: [String] = []

        // A page without a player: the song's own page is opened, and the song claimed in it.
        var run = Recorder(hasPlayer: false)
        run.play("aaaaaaaaaaa")
        await run.step("play a on a page without a player")
        run.rig.now += 2
        await run.step("2 s on")
        run.rig.tab.turn(to: .switchingPage)
        run.rig.tab.post(["t": "hello", "mediaSource": "ManagedMediaSource"])
        await run.step("the song's page is in")
        run.rig.tab.turn(to: .loaded(at: run.rig.now, hasPlayer: true))
        run.rig.player(1, "aaaaaaaaaaa", seconds: 30)
        run.rig.buffer(1, id: 1)
        run.rig.append(1, id: 1, MP4.audioHeader() + MP4.audioFragment(first: 0, count: 1407))
        run.rig.end(1, id: 1)
        await run.step("a arrives whole")
        // With nothing to fetch, a page that comes back without a player is warmed up on the last song.
        run.rig.tab.turn(to: .loaded(at: run.rig.now, hasPlayer: false))
        await run.step("the page comes back without a player")
        run.rig.now += 2
        await run.step("2 s on")
        log += run.log

        // The page's player never starts the song: its own page is opened once, then the song fails.
        run = Recorder()
        run.play("bbbbbbbbbbb")
        await run.step("play b")
        run.rig.now += 15
        await run.step("15 s without a buffer")
        run.rig.now += 31
        await run.step("31 s more")
        log += run.log

        // A failed tab is loaded again once for the song; failing again, the song fails with the tab's message.
        run = Recorder()
        run.rig.tab.phase = .failed("offline")
        run.play("ccccccccccc")
        await run.step("play c on a failed tab")
        run.rig.tab.turn(to: .loading)
        await run.step("the tab loads")
        run.rig.tab.turn(to: .failed("still offline"))
        await run.step("the tab fails again")
        log += run.log

        // The tab reloads under a fetch: the song is asked for again once the page is back.
        run = Recorder()
        run.play("ddddddddddd")
        await run.step("play d")
        run.rig.player(1, "ddddddddddd", seconds: 30)
        run.rig.buffer(1, id: 1)
        run.rig.append(1, id: 1, MP4.audioHeader() + MP4.audioFragment(first: 0, count: 94))
        await run.step("2 s in")
        run.rig.tab.turn(to: .loading)
        await run.step("the tab reloads")
        run.rig.tab.turn(to: .loaded(at: run.rig.now, hasPlayer: true))
        await run.step("the tab is back")
        log += run.log

        // A stream whose header never comes fails after half a minute.
        run = Recorder()
        run.play("eeeeeeeeeee")
        await run.step("play e")
        run.rig.player(1, "eeeeeeeeeee", seconds: 30)
        run.rig.buffer(1, id: 1)
        run.rig.append(1, id: 1, Data(repeating: 0, count: 64))
        await run.step("bytes without a header")
        run.rig.now += 31
        await run.step("31 s on")
        log += run.log

        // A stall: the player is asked again, then the song's page reopened, then the song given up.
        run = Recorder()
        run.play("fffffffffff")
        await run.step("play f")
        run.rig.player(1, "fffffffffff", seconds: 30)
        run.rig.buffer(1, id: 1)
        run.rig.append(1, id: 1, MP4.audioHeader() + MP4.audioFragment(first: 0, count: 94))
        run.rig.now += 0.3
        await run.step("2 s in")
        run.rig.now += 9
        await run.step("9 s without audio")
        run.rig.buffer(1, id: 2)
        run.rig.now += 9
        await run.step("a new buffer, and 9 s without audio again")
        run.rig.tab.post(["t": "hello", "mediaSource": "ManagedMediaSource"])
        run.rig.buffer(1, id: 3)
        await run.step("the reopened page's buffer")
        run.rig.now += 9
        await run.step("9 s without audio a third time")
        run.rig.now += 17
        await run.step("17 s more")
        log += run.log

        // The page's player turns to another song by itself: the job's song is asked for again at once.
        run = Recorder()
        run.play("ggggggggggg")
        await run.step("play g")
        run.rig.player(1, "ggggggggggg", seconds: 30)
        run.rig.buffer(1, id: 1)
        run.rig.append(1, id: 1, MP4.audioHeader() + MP4.audioFragment(first: 0, count: 94))
        await run.step("2 s in")
        run.rig.tab.post([
            "t": "player", "videoId": "zzzzzzzzzzz", "status": "OK", "seconds": 200, "isLive": false, "audio": [] as [Any],
        ])
        await run.step("the page turns to z")
        log += run.log

        // A stream of another length than the song's (an advert) is ignored; the song's own stream is read.
        run = Recorder()
        run.play("hhhhhhhhhhh")
        await run.step("play h")
        run.rig.player(1, "hhhhhhhhhhh", seconds: 30)
        run.rig.buffer(1, id: 1)
        run.rig.append(1, id: 1, MP4.audioHeader(seconds: 200) + MP4.audioFragment(first: 0, count: 94))
        await run.step("a 200 s stream")
        run.rig.buffer(1, id: 2)
        run.rig.append(1, id: 2, MP4.audioHeader(seconds: 30) + MP4.audioFragment(first: 0, count: 94))
        await run.step("a 30 s stream")
        log += run.log

        // The page starts a buffer over: what was cut off is dropped, and reading picks up at the next fragment.
        run = Recorder()
        run.play("iiiiiiiiiii")
        await run.step("play i")
        run.rig.player(1, "iiiiiiiiiii", seconds: 30)
        run.rig.buffer(1, id: 1)
        run.rig.append(1, id: 1, MP4.audioHeader() + MP4.audioFragment(first: 0, count: 94) + MP4.audioFragment(first: 94, count: 94).prefix(50))
        await run.step("2 s and a cut fragment")
        run.rig.tab.post(["t": "restart", "token": run.rig.tab.token(1) as Any, "id": 1])
        run.rig.append(1, id: 1, MP4.audioFragment(first: 188, count: 94))
        await run.step("the buffer starts over")
        log += run.log

        print("CAPTURE PATHS\n" + log.joined(separator: "\n"))
        #expect(log == Self.shippedPaths)
    }

    static let shippedPaths = [
        "# play a on a page without a player",
        "held true",
        "  a: held 0",
        "# 2 s on",
        "open https://music.youtube.com/watch?v=aaaaaaaaaaa",
        "  a: held 0",
        "# the song's page is in",
        "adopt T1 aaaaaaaaaaa",
        "  a: held 0",
        "# a arrives whole",
        "  a: held 1407",
        "# the page comes back without a player",
        "held false",
        "cancel T1",
        "  a: held 1407",
        "# 2 s on",
        "open https://music.youtube.com/watch?v=aaaaaaaaaaa",
        "  a: held 1407",
        "# play b",
        "held true",
        "load T1 bbbbbbbbbbb",
        "  b: held 0",
        "# 15 s without a buffer",
        "open https://music.youtube.com/watch?v=bbbbbbbbbbb",
        "  b: held 0",
        "# 31 s more",
        "held false",
        "cancel T1",
        "  b: held 0, failed: Couldn't load this song. Check your connection.",
        "# play c on a failed tab",
        "held true",
        "reload",
        "  c: held 0",
        "# the tab loads",
        "  c: held 0",
        "# the tab fails again",
        "held false",
        "cancel T1",
        "  c: held 0, failed: still offline",
        "# play d",
        "held true",
        "load T1 ddddddddddd",
        "  d: held 0",
        "# 2 s in",
        "  d: held 94",
        "# the tab reloads",
        "  d: held 94",
        "# the tab is back",
        "load T1 ddddddddddd",
        "  d: held 94",
        "# play e",
        "held true",
        "load T1 eeeeeeeeeee",
        "  e: held 0",
        "# bytes without a header",
        "  e: held 0",
        "# 31 s on",
        "held false",
        "cancel T1",
        "  e: held 0, failed: Couldn't load this song. Check your connection.",
        "# play f",
        "held true",
        "load T1 fffffffffff",
        "  f: held 0",
        "# 2 s in",
        "  f: held 94",
        "# 9 s without audio",
        "load T1 fffffffffff",
        "  f: held 94",
        "# a new buffer, and 9 s without audio again",
        "open https://music.youtube.com/watch?v=fffffffffff",
        "  f: held 94",
        "# the reopened page's buffer",
        "adopt T1 fffffffffff",
        "  f: held 94",
        "# 9 s without audio a third time",
        "pump T1 1.6053333333333333",
        "  f: held 94",
        "# 17 s more",
        "held false",
        "cancel T1",
        "  f: held 94, failed: This song stopped loading. Check your connection.",
        "# play g",
        "held true",
        "load T1 ggggggggggg",
        "  g: held 0",
        "# 2 s in",
        "  g: held 94",
        "# the page turns to z",
        "load T1 ggggggggggg",
        "  g: held 94",
        "# play h",
        "held true",
        "load T1 hhhhhhhhhhh",
        "  h: held 0",
        "# a 200 s stream",
        "  h: held 0",
        "# a 30 s stream",
        "  h: held 94",
        "# play i",
        "held true",
        "load T1 iiiiiiiiiii",
        "  i: held 0",
        "# 2 s and a cut fragment",
        "  i: held 94",
        "# the buffer starts over",
        "  i: held 188",
    ]

    static let shipped = [
        "# play a", "held true", "load T1 aaaaaaaaaaa",
        "# audio 0-2 s and 6-30 s",
        "# listener at 10 s", "pump T1 1.6053333333333333",
        // The second buffer starts the job's reading afresh: the same move of the page's playhead is not held back.
        "# second buffer, listener at 20 s", "pump T1 1.6053333333333333",
        "# a whole, b next", "held true", "cancel T1", "load T2 bbbbbbbbbbb",
        "# b plays",
        "# 9 s without audio", "load T2 bbbbbbbbbbb",
        "# audio again", "pump T2 3.8666666666666667",
        "# end of b", "held false", "cancel T2",
    ]
}

/// A broker on a fresh rig, and a log of what it asked of the page after each step, with how each song stands.
@MainActor
private final class Recorder {
    let rig: CaptureRig
    private(set) var log: [String] = []
    private var songs: [CapturedTrack] = []

    init(hasPlayer: Bool = true) {
        rig = CaptureRig(hasPlayer: hasPlayer)
    }

    func play(_ videoId: String) {
        songs.append(rig.broker.track(for: videoId, purpose: .playing))
    }

    func step(_ name: String) async {
        log += ["# " + name] + (await rig.asked())
        for song in songs {
            log.append("  \(song.videoId.prefix(1)): held \(song.buffer.heldPacketCount)\(song.failure.map { ", failed: \($0)" } ?? "")")
        }
    }
}
