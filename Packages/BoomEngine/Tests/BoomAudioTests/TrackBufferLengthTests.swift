import Foundation
import Testing
@testable import BoomAudio

/// A song's length comes from the network (the stream's header, the player's answer) and can be anything. What no
/// song can last is refused where it comes in, and no moment, however absurd, traps when turned into a packet.
@Suite struct TrackBufferLengthTests {
    private func info(duration: TimeInterval? = nil, packet: Int = 960) -> AudioTrackInfo {
        AudioTrackInfo(
            codec: .opus, timescale: 48_000, sampleRate: 48_000, channels: 2, magicCookie: Data(),
            defaultPacketDuration: packet, duration: duration)
    }

    /// 2^64 - 2 units over a timescale of 1 (an `mvhd` or `mehd` from the network), a WebM `Duration` of infinity,
    /// not a number, none at all, less than none, and more than a week.
    static let absurd: [TimeInterval] = [Double(UInt64.max - 1), .infinity, -.infinity, .nan, 0, -5, 700_000]

    @Test(arguments: absurd)
    func anAbsurdLengthFromTheStreamIsRefused(_ length: TimeInterval) {
        let buffer = TrackBuffer()
        buffer.setTrack(info(duration: length))
        #expect(buffer.duration == nil)
        #expect(buffer.expectedPacketCount == nil)
        // The player's answer stands in for it.
        buffer.setDuration(200)
        #expect(buffer.duration == 200)
        #expect(buffer.expectedPacketCount == 10_000)
    }

    @Test(arguments: absurd)
    func anAbsurdLengthFromThePlayerIsRefused(_ length: TimeInterval) {
        let buffer = TrackBuffer()
        buffer.setTrack(info(), duration: length)
        #expect(buffer.duration == nil)
        buffer.setDuration(length)
        #expect(buffer.duration == nil)
        // A real length still counts.
        buffer.setTrack(info(), duration: 200)
        #expect(buffer.duration == 200)
    }

    @Test func noMomentTrapsWhenTurnedIntoAPacket() {
        let buffer = TrackBuffer()
        buffer.setTrack(info(duration: 200))
        #expect(buffer.packetIndex(at: 1) == 50)
        #expect(buffer.packetIndex(at: .nan) == 0)
        #expect(buffer.packetIndex(at: -.infinity) == 0)
        #expect(buffer.packetIndex(at: -1) == 0)
        for seconds in [9e18, 1e300, .infinity] {
            #expect(buffer.packetIndex(at: seconds) > 10_000)
        }
    }

    /// Times a stream cannot have (beyond `latestMediaTime`, or before its start) are not kept, and do not trap.
    @Test func packetsAtTimesNoStreamCanHaveAreDropped() {
        let buffer = TrackBuffer()
        buffer.setTrack(info(duration: 200))
        buffer.append([
            AudioPacket(decodeTime: .max, duration: 960, data: Data([1])),
            AudioPacket(decodeTime: .max - 100, duration: 960, data: Data([1])),
            AudioPacket(decodeTime: latestMediaTime + 1, duration: 960, data: Data([1])),
            AudioPacket(decodeTime: .min, duration: 960, data: Data([1])),
            AudioPacket(decodeTime: 960, duration: 960, data: Data([1])),
        ])
        #expect(buffer.heldPacketCount == 1)
        #expect(buffer.packets(from: 1, limit: 1) == [Data([1])])
    }

    /// A stream with no length of its own, sealed at a packet far out, then a header with a huge packet length (a
    /// second buffer of the same song): the song's length, read on every tick of the clock, is a number, not a trap.
    @Test func aHugePacketLengthAfterAFarPacketDoesNotTrap() {
        let buffer = TrackBuffer()
        buffer.setTrack(info(packet: 1))
        buffer.append([AudioPacket(decodeTime: 1 << 47, duration: 1, data: Data([1]))])
        buffer.seal()
        buffer.setTrack(info(packet: Int(UInt32.max)))
        #expect(buffer.duration?.isFinite == true)
        #expect(buffer.time(ofPacket: 1 << 47).isFinite)
    }

    /// A kept song's file whose header was damaged on disk: each number just past what a real stream can state is
    /// refused (the song is then fetched again), and the last one a real stream can state is still read.
    @Test(arguments: [
        (#""sizes":[2,2]"#, #""sizes":[-2,6]"#, true),
        (#""packetDuration":960"#, #""packetDuration":4611686018427387904"#, true),
        (#""packetDuration":960"#, #""packetDuration":4294967296"#, true),
        (#""packetDuration":960"#, #""packetDuration":4294967295"#, false),
        (#""timescale":48000"#, #""timescale":0"#, true),
        (#""timescale":48000"#, #""timescale":4294967296"#, true),
        (#""statedPacketDuration":960"#, #""statedPacketDuration":4294967296"#, true),
        (#""statedPacketDuration":960"#, #""statedPacketDuration":0"#, true),
        (#""leadIn":0"#, #""leadIn":-1"#, true),
        (#""leadIn":0"#, #""leadIn":2880000"#, true),
        (#""leadIn":0"#, #""leadIn":2879999"#, false),
        (#""channels":2"#, #""channels":256"#, true),
        (#""channels":2"#, #""channels":-1"#, true),
        (#""channels":2"#, #""channels":255"#, false),
        (#""sampleRate":48000"#, #""sampleRate":0"#, true),
        (#""sampleRate":48000"#, #""sampleRate":-48000"#, true),
    ])
    func aDamagedFileDoesNotTrap(_ damage: (found: String, written: String, isRefused: Bool)) throws {
        let buffer = TrackBuffer()
        buffer.setTrack(info())
        buffer.append([0, 960].map { AudioPacket(decodeTime: $0, duration: 960, data: Data([1, 2])) })
        buffer.seal()
        let file = try #require(buffer.serialized())
        // "BOOMTRK1", the header's length (4 bytes), the header (JSON), the packets.
        let length = file[8..<12].reduce(0) { $0 << 8 | Int($1) }
        let header = String(decoding: file[12..<12 + length], as: UTF8.self)
        try #require(header.contains(damage.found))
        let damaged = Data(header.replacingOccurrences(of: damage.found, with: damage.written).utf8)
        var copy = file.prefix(8)
        withUnsafeBytes(of: UInt32(damaged.count).bigEndian) { copy.append(contentsOf: $0) }
        copy.append(damaged)
        copy.append(file[(12 + length)...])
        let read = TrackBuffer(serialized: copy)
        #expect((read == nil) == damage.isRefused)
        #expect(read?.duration?.isFinite != false)
    }
}
