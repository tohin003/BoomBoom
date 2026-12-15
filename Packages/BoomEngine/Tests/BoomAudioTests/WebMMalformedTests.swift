import Foundation
import Testing
@testable import BoomAudio

/// Builds small WebM Opus streams in the shape YouTube serves them (a header, then clusters of simple blocks), with
/// times, scales and delays that can be set to nonsense on purpose.
private enum WebM {
    /// An element with an eight-byte size, as some muxers write it.
    static func element(_ id: [UInt8], _ body: Data) -> Data {
        Data(id) + Data([0x01]) + Data((0..<7).map { UInt8((UInt64(body.count) >> (48 - 8 * UInt64($0))) & 0xFF) }) + body
    }

    static func unsigned(_ id: [UInt8], _ value: UInt64) -> Data {
        element(id, Data((0..<8).map { UInt8((value >> (56 - 8 * UInt64($0))) & 0xFF) }))
    }

    static func float(_ id: [UInt8], _ value: Double) -> Data {
        unsigned(id, value.bitPattern)
    }

    /// An element of unknown size, stepped into (a segment or a cluster).
    static func open(_ id: [UInt8]) -> Data {
        Data(id) + Data([0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
    }

    /// Version 1, `channels` channels (two), a pre-skip of 312, 48 kHz, no gain, mapping family 0.
    static func opusHead(channels: UInt8 = 2) -> Data {
        Data("OpusHead".utf8) + Data([1, channels, 0x38, 0x01, 0x80, 0xBB, 0, 0, 0, 0, 0])
    }

    /// With `channels`, the track's Audio element states that many channels too.
    static func header(
        timestampScale: UInt64 = 1_000_000, duration: Double = 12_000, codecDelay: UInt64 = 6_500_000,
        headChannels: UInt8 = 2, channels: UInt64? = nil
    ) -> Data {
        let info = element(
            [0x15, 0x49, 0xA9, 0x66], unsigned([0x2A, 0xD7, 0xB1], timestampScale) + float([0x44, 0x89], duration))
        let audio = channels.map { element([0xE1], unsigned([0x9F], $0)) } ?? Data()
        let entry = element(
            [0xAE],
            unsigned([0xD7], 1) + unsigned([0x83], 2) + element([0x86], Data("A_OPUS".utf8))
                + element([0x63, 0xA2], opusHead(channels: headChannels)) + unsigned([0x56, 0xAA], codecDelay) + audio)
        return element([0x1A, 0x45, 0xDF, 0xA3], Data()) + open([0x18, 0x53, 0x80, 0x67]) + info
            + element([0x16, 0x54, 0xAE, 0x6B], entry)
    }

    /// A cluster at `timestamp` ticks, with one 20 ms Opus packet at each of `blocks` ticks after it.
    static func cluster(timestamp: UInt64, blocks: [Int16]) -> Data {
        open([0x1F, 0x43, 0xB6, 0x75]) + unsigned([0xE7], timestamp) + blocks.map { relative in
            let bits = UInt16(bitPattern: relative)
            return element([0xA3], Data([0x81, UInt8(bits >> 8), UInt8(bits & 0xFF), 0x80, 0xFC, 0xFF, 0xFE]))
        }.reduce(Data(), +)
    }
}

private func packets(_ data: Data) throws -> (AudioTrackInfo?, [AudioPacket]) {
    var info: AudioTrackInfo?
    var packets: [AudioPacket] = []
    for event in try WebMDemuxer().feed(data) {
        switch event {
        case .track(let track): info = track
        case .packets(let more): packets += more
        }
    }
    return (info, packets)
}

private func expectCorrupt(_ data: Data, sourceLocation: SourceLocation = #_sourceLocation) {
    let error = #expect(throws: DemuxError.self, sourceLocation: sourceLocation) { _ = try packets(data) }
    if let error, case .corrupt = error { return }
    if let error { Issue.record("refused as \(error), not as corrupt", sourceLocation: sourceLocation) }
}

@Suite struct WebMMalformedTests {
    /// A stream as YouTube stamps it (packet k at about 20k + 1 ms) gives one packet every 960 samples, from 0.
    @Test func aRealShapedStreamGivesItsPacketsAsBefore() throws {
        let (info, found) = try packets(
            WebM.header() + WebM.cluster(timestamp: 0, blocks: [1, 21, 41]) + WebM.cluster(timestamp: 60, blocks: [1, 21]))
        #expect(info?.leadIn == 312)
        #expect(info?.duration == 12)
        #expect(found.map(\.decodeTime) == [0, 960, 1920, 2880, 3840])
        #expect(found.allSatisfy { $0.duration == 960 && $0.data == Data([0xFC, 0xFF, 0xFE]) })
    }

    /// The test tone (ffmpeg's WebM, the shape YouTube serves) gives exactly the packets the parser gave before these
    /// bounds: a digest of every packet's time, length and bytes, recorded from the parser at the last commit.
    @Test func theTestToneGivesTheSamePacketsAsBefore() throws {
        let url = try #require(Bundle.module.url(forResource: "sine-opus.webm", withExtension: nil, subdirectory: "Fixtures"))
        let (info, found) = try packets(try Data(contentsOf: url))
        var digest: UInt64 = 0xCBF2_9CE4_8422_2325
        func mix(_ bytes: some Sequence<UInt8>) {
            for byte in bytes { digest = (digest ^ UInt64(byte)) &* 0x0100_0000_01B3 }
        }
        for packet in found {
            mix(withUnsafeBytes(of: packet.decodeTime.bigEndian, Array.init))
            mix(withUnsafeBytes(of: Int64(packet.duration).bigEndian, Array.init))
            mix(packet.data)
        }
        print("WEBM DIGEST \(found.count) \(String(digest, radix: 16)) leadIn \(info?.leadIn ?? -1)")
        #expect(found.count == 601)
        #expect(String(digest, radix: 16) == Self.toneDigest)
    }

    static let toneDigest = "d78b8d9d28b934ea"

    @Test func aCodecDelayOfAMinuteOrMoreIsRefused() {
        expectCorrupt(WebM.header(codecDelay: .max))
        expectCorrupt(WebM.header(codecDelay: 60_000_000_000))
    }

    @Test func aClusterNoStreamCanHaveIsRefused() {
        expectCorrupt(WebM.header() + WebM.cluster(timestamp: .max, blocks: [1]))
        expectCorrupt(WebM.header() + WebM.cluster(timestamp: UInt64(Int64.max) - 10, blocks: [32_767]))
    }

    @Test func aTimeScaleThatPutsPacketsWhereNoStreamCanBeIsRefused() {
        expectCorrupt(WebM.header(timestampScale: .max) + WebM.cluster(timestamp: 1, blocks: [0]))
        expectCorrupt(WebM.header(timestampScale: .max) + WebM.cluster(timestamp: 0, blocks: [-32_768]))
        expectCorrupt(WebM.header(timestampScale: 1 << 40) + WebM.cluster(timestamp: 1 << 30, blocks: [0]))
    }

    /// An endless or meaningless stated length passes through the parser as it is; the buffer refuses it.
    @Test func anEndlessLengthIsLeftToTheBuffer() throws {
        for length in [Double.infinity, .nan] {
            let (info, _) = try packets(WebM.header(duration: length))
            let buffer = TrackBuffer()
            buffer.setTrack(try #require(info))
            #expect(buffer.duration == nil)
        }
    }

    /// An Opus header that states no channels leaves the count to the track's Audio element; one no stream can have
    /// (it would trap the decoder as the song starts) is refused as corrupt.
    @Test func anImpossibleChannelCountIsRefused() throws {
        #expect(try packets(WebM.header(headChannels: 0, channels: 6)).0?.channels == 6)
        expectCorrupt(WebM.header(headChannels: 0, channels: 1 << 32))
        expectCorrupt(WebM.header(headChannels: 0, channels: 256))
    }
}

/// Whatever a track says (a stream that lies, a file damaged on disk), the decoder refuses what it cannot take rather
/// than trapping on it.
@Suite struct PacketDecoderLimitTests {
    static let tracks: [AudioTrackInfo] = [
        AudioTrackInfo(codec: .opus, timescale: 48_000, sampleRate: 48_000, channels: 1 << 32, magicCookie: Data()),
        AudioTrackInfo(codec: .opus, timescale: 48_000, sampleRate: 48_000, channels: -1, magicCookie: Data()),
        AudioTrackInfo(
            codec: .opus, timescale: 48_000, sampleRate: 48_000, channels: 2, magicCookie: Data(),
            defaultPacketDuration: 1 << 33),
        AudioTrackInfo(
            codec: .opus, timescale: 48_000, sampleRate: 48_000, channels: 2, magicCookie: Data(),
            defaultPacketDuration: Int(UInt32.max)),
        AudioTrackInfo(codec: .opus, timescale: 48_000, sampleRate: 48_000, channels: 2, magicCookie: Data(), defaultPacketDuration: -5),
        AudioTrackInfo(codec: .aac, timescale: 48_000, sampleRate: 48_000, channels: 1 << 32, magicCookie: Data()),
        AudioTrackInfo(codec: .aac, timescale: 48_000, sampleRate: .infinity, channels: 2, magicCookie: Data()),
    ]

    @Test(arguments: tracks)
    func aTrackTheDecoderCannotTakeIsRefused(_ track: AudioTrackInfo) {
        #expect(throws: DecodeError.self) { try PacketDecoder(track: track) }
    }
}
