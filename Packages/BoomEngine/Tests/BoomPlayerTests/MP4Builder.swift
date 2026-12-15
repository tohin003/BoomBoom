import BoomAudio
import Foundation
import Testing

/// Expects `work` to refuse its bytes as corrupt: the usual way a parser fails a stream.
func expectCorrupt(_ work: () throws -> some Any, sourceLocation: SourceLocation = #_sourceLocation) {
    let error = #expect(throws: DemuxError.self, sourceLocation: sourceLocation) { _ = try work() }
    if let error, case .corrupt = error { return }
    if let error { Issue.record("refused as \(error), not as corrupt", sourceLocation: sourceLocation) }
}

/// Builds small fragmented MP4 streams (an init segment, then `moof mdat` fragments) in the shape a web player
/// appends them, for the demuxer and capture tests. Sizes, times and flags can be set to nonsense on purpose.
enum MP4 {
    static func u8(_ value: UInt8) -> Data { Data([value]) }
    static func u16(_ value: UInt16) -> Data { Data([UInt8(value >> 8), UInt8(value & 0xFF)]) }
    static func u32(_ value: UInt32) -> Data { Data((0..<4).map { UInt8((value >> (24 - 8 * $0)) & 0xFF) }) }
    static func u64(_ value: UInt64) -> Data { u32(UInt32(value >> 32)) + u32(UInt32(value & 0xFFFF_FFFF)) }
    static func zeros(_ count: Int) -> Data { Data(count: count) }

    static func box(_ type: String, _ parts: Data...) -> Data {
        let body = parts.reduce(Data(), +)
        return u32(UInt32(8 + body.count)) + Data(type.utf8) + body
    }

    /// A box with a version and flags.
    static func full(_ type: String, version: UInt8 = 0, flags: UInt32 = 0, _ parts: Data...) -> Data {
        box(type, [u32(UInt32(version) << 24 | flags)] + parts)
    }

    private static func box(_ type: String, _ parts: [Data]) -> Data {
        let body = parts.reduce(Data(), +)
        return u32(UInt32(8 + body.count)) + Data(type.utf8) + body
    }

    /// `ftyp` and `moov` for one track. `entry` is the sample description; `seconds` the stated length (0: none).
    private static func header(
        handler: String, timescale: UInt32, seconds: UInt32, entry: Data, trackID: UInt32, defaultDuration: UInt32,
        leadIn: Int64? = nil
    ) -> Data {
        let edit = leadIn.map {
            box("edts", full("elst", version: 1, u32(1), u64(0), u64(UInt64(bitPattern: $0)), u32(0x0001_0000)))
        }
        return box("ftyp", Data("iso6".utf8), u32(0))
            + box(
                "moov",
                full("mvhd", zeros(8), u32(timescale), u32(seconds * timescale), zeros(80)),
                box(
                    "trak",
                    full("tkhd", flags: 3, zeros(8), u32(trackID), zeros(68)),
                    edit ?? Data(),
                    box(
                        "mdia",
                        full("mdhd", zeros(8), u32(timescale), u32(0), zeros(4)),
                        full("hdlr", u32(0), Data(handler.utf8), zeros(13)),
                        box("minf", box("stbl", full("stsd", u32(1), entry))))),
                box("mvex", full("trex", u32(trackID), u32(1), u32(defaultDuration), u32(0), u32(0))))
    }

    /// AAC-LC, 48 kHz, stereo, 1024 timeline units a packet. Other `channels` are stated by the sample entry alone
    /// (the AudioSpecificConfig then says 0: "see elsewhere").
    static func audioHeader(seconds: UInt32 = 0, leadIn: Int64? = nil, trackID: UInt32 = 1, channels: UInt16 = 2) -> Data {
        // The elementary stream descriptor around the AudioSpecificConfig 0x11 0x90 (AAC-LC, 48 kHz, two channels).
        let descriptor = Data([
            0x03, 25, 0x00, 0x01, 0x00,
            0x04, 17, 0x40, 0x15, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
            0x05, 2, 0x11, channels == 2 ? 0x90 : 0x80,
            0x06, 1, 0x02,
        ])
        let entry = box(
            "mp4a", zeros(6), u16(1), zeros(8), u16(channels), u16(16), zeros(4), u32(48_000 << 16),
            full("esds", descriptor))
        return header(
            handler: "soun", timescale: 48_000, seconds: seconds, entry: entry, trackID: trackID, defaultDuration: 1024,
            leadIn: leadIn)
    }

    /// A real `avcC` (H.264 Baseline 3.0, 16x16), so that Apple's decoder takes the format.
    static let avcC = Data([
        0x01, 0x42, 0xC0, 0x1E, 0xFF, 0xE1, 0x00, 0x0A, 0x67, 0x42, 0xC0, 0x1E, 0xDA, 0x02, 0x80, 0xBF, 0xE5, 0x84,
        0x01, 0x00, 0x04, 0x68, 0xCE, 0x3C, 0x80,
    ])

    /// H.264 at `timescale` units a second, 16x16, with no default sample length (each fragment states its own).
    static func videoHeader(timescale: UInt32 = 1000, seconds: UInt32 = 0, leadIn: Int64? = nil, trackID: UInt32 = 1) -> Data {
        let entry = box(
            "avc1", zeros(6), u16(1), zeros(16), u16(16), u16(16), zeros(50), box("avcC", avcC))
        return header(
            handler: "vide", timescale: timescale, seconds: seconds, entry: entry, trackID: trackID, defaultDuration: 0,
            leadIn: leadIn)
    }

    /// One sample of a fragment. Nil fields are left to the defaults.
    struct Sample {
        var size: UInt32
        var duration: UInt32? = nil
        var flags: UInt32? = nil
        var offset: Int32? = nil
    }

    /// A `moof` and its `mdat`. `base` is the first sample's decode time; with `tfdtVersion` 0 it is cut to 32 bits.
    /// The payload of each sample is its size in bytes of the sample's number.
    static func fragment(
        trackID: UInt32 = 1, base: UInt64, tfdtVersion: UInt8 = 1, samples: [Sample], trunCount: UInt32? = nil
    ) -> Data {
        var trunFlags: UInt32 = 0x1 | 0x200
        if samples.contains(where: { $0.duration != nil }) { trunFlags |= 0x100 }
        if samples.contains(where: { $0.flags != nil }) { trunFlags |= 0x400 }
        if samples.contains(where: { $0.offset != nil }) { trunFlags |= 0x800 }
        func trun(dataOffset: UInt32) -> Data {
            var rows = Data()
            for sample in samples {
                if trunFlags & 0x100 != 0 { rows += u32(sample.duration ?? 0) }
                rows += u32(sample.size)
                if trunFlags & 0x400 != 0 { rows += u32(sample.flags ?? 0) }
                if trunFlags & 0x800 != 0 { rows += u32(UInt32(bitPattern: sample.offset ?? 0)) }
            }
            return full("trun", version: 1, flags: trunFlags, u32(trunCount ?? UInt32(samples.count)), u32(dataOffset), rows)
        }
        let tfdt = tfdtVersion == 1 ? full("tfdt", version: 1, u64(base)) : full("tfdt", u32(UInt32(truncatingIfNeeded: base)))
        func moof(dataOffset: UInt32) -> Data {
            box("moof", full("mfhd", u32(1)), box("traf", full("tfhd", u32(trackID)), tfdt, trun(dataOffset: dataOffset)))
        }
        let size = moof(dataOffset: 0).count
        let payload = samples.enumerated().reduce(Data()) { $0 + Data(repeating: UInt8($1.offset & 0xFF), count: Int($1.element.size)) }
        return moof(dataOffset: UInt32(size + 8)) + box("mdat", payload)
    }

    /// AAC packets from `first` (a packet number) on, `count` of them, four bytes each.
    static func audioFragment(first: Int, count: Int, trackID: UInt32 = 1) -> Data {
        fragment(trackID: trackID, base: UInt64(first * 1024), samples: Array(repeating: Sample(size: 4), count: count))
    }
}
