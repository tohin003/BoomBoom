import BoomAudio
import BoomModels
import Foundation
import Testing
@testable import BoomPlayer

/// A kept song's file damaged on disk, in a song long enough (10,000 packets) for its numbers to overflow where they
/// are used. It is refused when read and the song is fetched again: it never reaches the engine's readout, the
/// player or the decoder.
@MainActor
@Suite struct DamagedKeptSongTests {
    private static let song = "mmmmmmmmmmm"

    /// What the file says, and what it says instead.
    nonisolated static let damages: [[(String, String)]] = [
        // The packet length: the engine's readout multiplies it by the packets held, on every tick of the clock.
        [(#""packetDuration":1024"#, #""packetDuration":4611686018427387904"#)],
        // The lead-in: the player turns it into frames as it places the song.
        [(#""leadIn":0"#, #""leadIn":9223372036854775807"#)],
        // An Opus stream's stated packet length: the decoder takes it for its frames a packet.
        [(#""codec":"aac""#, #""codec":"opus""#), (#""statedPacketDuration":1024"#, #""statedPacketDuration":8589934592"#)],
    ]

    @Test(arguments: damages)
    func aDamagedKeptSongIsFetchedAgain(_ damage: [(String, String)]) async throws {
        let rig = CaptureRig()
        try Self.damaged(try Self.keptFile(), damage).write(to: rig.folder.appending(path: "cache/\(Self.song).boomtrk"))
        let engine = LiveEngine(broker: rig.broker, system: SystemAudio(), rendersOffline: true)
        defer { engine.stop() }
        engine.load(Song(videoId: Self.song, title: "Song"), autoplay: false, startAt: 0)
        // The readout, as the clock reads it; meanwhile the player places the song on its own queue.
        _ = engine.formatDescription
        try await Task.sleep(for: .milliseconds(200))
        #expect(await rig.asked().contains("load T1 \(Self.song)"))
    }

    /// A real kept song: AAC, 10,000 packets, as the cache writes it.
    private static func keptFile() throws -> Data {
        let buffer = TrackBuffer()
        for event in try FragmentedMP4Demuxer().feed(MP4.audioHeader() + MP4.audioFragment(first: 0, count: 10_000)) {
            switch event {
            case .track(let info): buffer.setTrack(info)
            case .packets(let packets): buffer.append(packets)
            }
        }
        buffer.seal()
        return try #require(buffer.serialized())
    }

    /// The file with its header (JSON, after "BOOMTRK1" and the header's length) changed.
    private static func damaged(_ file: Data, _ changes: [(String, String)]) throws -> Data {
        let length = file[8..<12].reduce(0) { $0 << 8 | Int($1) }
        var header = String(decoding: file[12..<12 + length], as: UTF8.self)
        for (found, written) in changes {
            try #require(header.contains(found))
            header = header.replacingOccurrences(of: found, with: written)
        }
        var copy = file.prefix(8)
        withUnsafeBytes(of: UInt32(header.utf8.count).bigEndian) { copy.append(contentsOf: $0) }
        copy.append(Data(header.utf8))
        copy.append(file[(12 + length)...])
        return copy
    }
}
