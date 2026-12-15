import BoomAudio
import Foundation
import Testing

/// The picture parser on fragmented MP4 built here: the header, pictures in pieces of any size, a jump to a later
/// fragment, and bytes no real stream has (refused as corrupt, never a trap).
@Suite struct VideoDemuxerTests {
    private static let header = MP4.videoHeader(timescale: 1000, seconds: 10)
    private static let info = VideoTrackInfo(
        timescale: 1000, width: 16, height: 16, avcC: MP4.avcC, leadIn: 0, duration: 10)

    /// One second of pictures from `second` on: a whole picture shown late, then two that are decoded from it.
    private static func second(_ second: Int) -> Data {
        MP4.fragment(base: UInt64(second) * 1000, samples: [
            MP4.Sample(size: 5, duration: 400, flags: 0, offset: 100),
            MP4.Sample(size: 3, duration: 300, flags: 0x1_0000, offset: 0),
            MP4.Sample(size: 2, duration: 300, flags: 0x1_0000, offset: -50),
        ])
    }

    private static func pictures(_ second: Int) -> [VideoSample] {
        let start = Int64(second) * 1000
        return [
            VideoSample(decodeTime: start, presentationOffset: 100, duration: 400, isSync: true, data: Data(repeating: 0, count: 5)),
            VideoSample(decodeTime: start + 400, presentationOffset: 0, duration: 300, isSync: false, data: Data(repeating: 1, count: 3)),
            VideoSample(decodeTime: start + 700, presentationOffset: -50, duration: 300, isSync: false, data: Data(repeating: 2, count: 2)),
        ]
    }

    @Test func readsTheHeaderThenEachFragmentsPictures() throws {
        let demuxer = FragmentedMP4VideoDemuxer()
        #expect(try demuxer.feed(Self.header + Self.second(0)) == [.track(Self.info), .samples(Self.pictures(0))])
        #expect(try demuxer.feed(Self.second(1)) == [.samples(Self.pictures(1))])
        #expect(demuxer.track == Self.info)
    }

    @Test(arguments: [1, 7, 64, 4096])
    func bytesMayArriveInPiecesOfAnySize(piece: Int) throws {
        let stream = Self.header + Self.second(0) + Self.second(1)
        let demuxer = FragmentedMP4VideoDemuxer()
        var events: [VideoDemuxEvent] = []
        for start in stride(from: 0, to: stream.count, by: piece) {
            events += try demuxer.feed(stream.subdata(in: start..<min(start + piece, stream.count)))
        }
        #expect(events == [.track(Self.info), .samples(Self.pictures(0)), .samples(Self.pictures(1))])
    }

    @Test func aJumpStartsAgainAtALaterFragment() throws {
        let demuxer = FragmentedMP4VideoDemuxer()
        _ = try demuxer.feed(Self.header + Self.second(0))
        // The player drops what it was appending (half a fragment here) and appends from a later moment.
        #expect(try demuxer.feed(Self.second(1).prefix(20)) == [])
        demuxer.reset()
        #expect(try demuxer.feed(Self.second(30)) == [.samples(Self.pictures(30))])
        // Without a reset a later fragment simply follows.
        #expect(try demuxer.feed(Self.second(45)) == [.samples(Self.pictures(45))])
    }

    @Test func aFragmentCutShortWaitsForTheRest() throws {
        let demuxer = FragmentedMP4VideoDemuxer()
        let fragment = Self.second(0)
        #expect(try demuxer.feed(Self.header + fragment.prefix(fragment.count - 3)) == [.track(Self.info)])
        #expect(try demuxer.feed(fragment.suffix(3)) == [.samples(Self.pictures(0))])
    }

    @Test func anEditListShiftsThePictures() throws {
        var shifted = Self.info
        shifted.leadIn = 80
        #expect(try FragmentedMP4VideoDemuxer().feed(MP4.videoHeader(seconds: 10, leadIn: 80)) == [.track(shifted)])
        // An empty edit (-1) is a pause before the track, not a lead-in.
        #expect(try FragmentedMP4VideoDemuxer().feed(MP4.videoHeader(seconds: 10, leadIn: -1)) == [.track(Self.info)])
    }

    @Test func picturesBeforeTheHeaderAreRefused() {
        #expect(throws: DemuxError.missingHeader) { try FragmentedMP4VideoDemuxer().feed(Self.second(0)) }
    }

    @Test func boxesWhoseSizesMakeNoSenseAreRefused() {
        // Smaller than its own header.
        expectCorrupt { try FragmentedMP4VideoDemuxer().feed(MP4.u32(4) + Data("moov".utf8) + MP4.zeros(8)) }
        // A box in the header that runs past the header's end.
        expectCorrupt {
            try FragmentedMP4VideoDemuxer().feed(MP4.box("moov", MP4.u32(1000), Data("trak".utf8), MP4.zeros(8)))
        }
        // Larger than any picture box can be.
        expectCorrupt { try FragmentedMP4VideoDemuxer().feed(MP4.u32(1) + Data("mdat".utf8) + MP4.u64(1 << 40)) }
    }

    @Test func aPictureThatOverrunsItsDataIsRefused() throws {
        let demuxer = FragmentedMP4VideoDemuxer()
        _ = try demuxer.feed(Self.header)
        let fragment = MP4.fragment(base: 0, samples: [MP4.Sample(size: 50, duration: 1000)])
        let moof = fragment.prefix(fragment.count - (8 + 50))
        expectCorrupt { try demuxer.feed(moof + MP4.box("mdat", MP4.zeros(10))) }
    }

    @Test func aRunOfMoreThanAMillionPicturesIsRefused() throws {
        let demuxer = FragmentedMP4VideoDemuxer()
        _ = try demuxer.feed(Self.header)
        expectCorrupt {
            try demuxer.feed(MP4.fragment(base: 0, samples: [MP4.Sample(size: 1, duration: 1)], trunCount: 2_000_000))
        }
    }

    /// Starts past any real time (2^48 timeline units), up to ones that overflow when a picture's length is added.
    @Test(arguments: [UInt64(1) << 63, UInt64(Int64.max) - 10, UInt64.max, (UInt64(1) << 48) - 500])
    func aFragmentStartingWhereNoStreamCanBeIsRefused(base: UInt64) throws {
        let demuxer = FragmentedMP4VideoDemuxer()
        _ = try demuxer.feed(Self.header)
        expectCorrupt { try demuxer.feed(MP4.fragment(base: base, samples: [MP4.Sample(size: 1, duration: 1000)])) }
    }

    @Test func anEditOrATimescaleNoStreamCanHaveIsRefused() {
        expectCorrupt { try FragmentedMP4VideoDemuxer().feed(MP4.videoHeader(timescale: 1000, leadIn: 60_000)) }
        expectCorrupt { try FragmentedMP4VideoDemuxer().feed(MP4.videoHeader(timescale: 1000, leadIn: .max)) }
        expectCorrupt { try FragmentedMP4VideoDemuxer().feed(MP4.videoHeader(timescale: UInt32(Int32.max) + 1)) }
    }
}
