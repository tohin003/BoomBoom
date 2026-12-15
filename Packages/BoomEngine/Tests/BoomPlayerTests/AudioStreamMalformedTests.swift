import BoomAudio
import Foundation
import Testing

/// Audio bytes and lengths no real stream has: the parser refuses them as corrupt, and nothing traps.
@Suite struct AudioStreamMalformedTests {
    /// Starts past any real time (2^48 timeline units), up to ones that overflow when a packet's length is added.
    @Test(arguments: [UInt64(1) << 63, UInt64(Int64.max) - 10, UInt64.max, (UInt64(1) << 48) - 500])
    func aFragmentStartingWhereNoStreamCanBeIsRefused(base: UInt64) throws {
        let demuxer = FragmentedMP4Demuxer()
        _ = try demuxer.feed(MP4.audioHeader())
        expectCorrupt { try demuxer.feed(MP4.fragment(base: base, samples: [MP4.Sample(size: 4), MP4.Sample(size: 4)])) }
    }

    @Test func anEditThatSkipsAMinuteOrMoreIsRefused() throws {
        let events = try FragmentedMP4Demuxer().feed(MP4.audioHeader(leadIn: 2112))
        guard case .track(let info) = events.first else { Issue.record("no header in \(events)"); return }
        #expect(info.leadIn == 2112)
        expectCorrupt { try FragmentedMP4Demuxer().feed(MP4.audioHeader(leadIn: 48_000 * 60)) }
        expectCorrupt { try FragmentedMP4Demuxer().feed(MP4.audioHeader(leadIn: .max)) }
    }

    /// A channel count only the sample entry states (the AAC setup leaves it open): one a stream can have is taken,
    /// one beyond what any stream has is refused as corrupt. The sample rate is a 16.16 field or the setup's table:
    /// always a number above 0.
    @Test func anImpossibleChannelCountIsRefused() throws {
        let events = try FragmentedMP4Demuxer().feed(MP4.audioHeader(channels: 6))
        guard case .track(let info) = events.first else { Issue.record("no header in \(events)"); return }
        #expect(info.channels == 6)
        expectCorrupt { try FragmentedMP4Demuxer().feed(MP4.audioHeader(channels: 256)) }
        expectCorrupt { try FragmentedMP4Demuxer().feed(MP4.audioHeader(channels: .max)) }
    }

    @Test func aRunOfMoreThanAMillionPacketsIsRefused() throws {
        let demuxer = FragmentedMP4Demuxer()
        _ = try demuxer.feed(MP4.audioHeader())
        expectCorrupt { try demuxer.feed(MP4.fragment(base: 0, samples: [MP4.Sample(size: 4)], trunCount: 2_000_000)) }
    }

    @Test func anAbsurdLengthLeavesThePacketCountUnknown() throws {
        guard case .track(let info) = try FragmentedMP4Demuxer().feed(MP4.audioHeader()).first else {
            Issue.record("no header")
            return
        }
        let buffer = TrackBuffer()
        buffer.setTrack(info)
        for length in [1e300, .infinity, .nan] {
            buffer.setDuration(length)
            #expect(buffer.expectedPacketCount == nil)
        }
        buffer.setDuration(180)
        #expect(buffer.expectedPacketCount == 8438)
    }
}
