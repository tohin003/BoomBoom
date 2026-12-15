import Foundation

/// What the Mac's video mode needs to know about a captured H.264 picture stream.
public struct VideoTrackInfo: Sendable, Equatable {
    /// Units per second of `VideoSample.decodeTime`, `presentationOffset` and `duration`.
    public var timescale: Int
    public var width: Int
    public var height: Int
    /// The `avcC` record (the H.264 parameter sets), in the form Apple's decoder takes it.
    public var avcC: Data
    /// Timeline units the stream's edit list skips: a picture is shown at its presentation time minus this.
    public var leadIn: Int64
    /// The stream's whole length in seconds, when its header says.
    public var duration: TimeInterval?

    public init(
        timescale: Int, width: Int, height: Int, avcC: Data, leadIn: Int64 = 0, duration: TimeInterval? = nil
    ) {
        self.timescale = timescale
        self.width = width
        self.height = height
        self.avcC = avcC
        self.leadIn = leadIn
        self.duration = duration
    }
}

/// One compressed picture and where it sits on the stream's timeline.
public struct VideoSample: Sendable, Equatable {
    /// In `VideoTrackInfo.timescale` units from the start of the stream.
    public var decodeTime: Int64
    /// Added to the decode time to give the presentation time (pictures are stored out of display order).
    public var presentationOffset: Int64
    public var duration: Int
    /// A picture the decoder can start from.
    public var isSync: Bool
    public var data: Data

    public init(decodeTime: Int64, presentationOffset: Int64, duration: Int, isSync: Bool, data: Data) {
        self.decodeTime = decodeTime
        self.presentationOffset = presentationOffset
        self.duration = duration
        self.isSync = isSync
        self.data = data
    }
}

public enum VideoDemuxEvent: Sendable, Equatable {
    /// The stream's header was read. Always comes before the first samples.
    case track(VideoTrackInfo)
    case samples([VideoSample])
}

/// Reads the fragmented MP4 H.264 pictures a web player appends to a media source buffer (`ftyp moov`, then `moof
/// mdat` pairs), as `FragmentedMP4Demuxer` reads the audio. Bytes may arrive in pieces of any size; `reset()` mirrors
/// the buffer's `abort()`.
public final class FragmentedMP4VideoDemuxer {
    public private(set) var track: VideoTrackInfo?

    private var pending = Data()
    private var streamOffset: Int64 = 0
    private var trackID: UInt32?
    private var defaults = SampleDefaults()
    private var fragment: Fragment?

    /// What a fragment's samples are when their run does not say.
    private struct SampleDefaults {
        var duration: UInt32?
        var size: UInt32?
        var flags: UInt32 = 0
    }

    private struct Sample {
        var duration: UInt32?
        var size: UInt32?
        var flags: UInt32
        var offset: Int64
    }

    private struct Run {
        var dataOffset: Int64?
        var samples: [Sample]
    }

    private struct Fragment {
        var moofStart: Int64
        var baseDecodeTime: Int64
        var runs: [Run]
    }

    /// No picture box comes near this; a larger size means the bytes are not what they claim.
    private static let largestBox = 256 << 20
    /// `sample_is_non_sync_sample` in the sample flags.
    private static let nonSyncFlag: UInt32 = 0x1_0000

    public init() {}

    public func reset() {
        pending.removeAll(keepingCapacity: true)
        streamOffset = 0
        fragment = nil
    }

    public func feed(_ data: Data) throws -> [VideoDemuxEvent] {
        pending.append(data)
        var events: [VideoDemuxEvent] = []
        var consumed = 0
        do {
            try pending.withUnsafeBytes { raw in
                while raw.count - consumed >= 8 {
                    var header = ByteCursor(raw, offset: consumed)
                    var size = Int(try header.u32())
                    let type = try header.fourCC()
                    var headerLength = 8
                    if size == 1 {
                        guard header.remaining >= 8 else { break }
                        let large = try header.u64()
                        guard large <= UInt64(Self.largestBox) else {
                            throw DemuxError.corrupt("box '\(type)' claims \(large) bytes")
                        }
                        size = Int(large)
                        headerLength = 16
                    } else if size == 0 {
                        throw DemuxError.unsupported("box '\(type)' runs to the end of the stream")
                    }
                    guard size >= headerLength, size <= Self.largestBox else {
                        throw DemuxError.corrupt("box '\(type)' claims \(size) bytes")
                    }
                    guard raw.count - consumed >= size else { break }

                    var body = ByteCursor(raw, offset: consumed + headerLength, end: consumed + size)
                    let boxStart = streamOffset + Int64(consumed)
                    switch type {
                    case "moov":
                        let info = try parseMovie(&body)
                        track = info
                        events.append(.track(info))
                    case "moof":
                        fragment = try parseFragment(&body, moofStart: boxStart)
                    case "mdat":
                        let samples = try extractSamples(body, payloadStart: boxStart + Int64(headerLength))
                        if !samples.isEmpty { events.append(.samples(samples)) }
                    default:
                        break
                    }
                    consumed += size
                }
            }
        } catch {
            reset()
            throw error
        }
        if consumed > 0 {
            pending.removeSubrange(pending.startIndex..<pending.startIndex + consumed)
            streamOffset += Int64(consumed)
        }
        return events
    }

    // MARK: The header (moov)

    private struct TrackHeader {
        var id: UInt32 = 0
        var timescale = 0
        var leadIn: Int64 = 0
        var isVideo = false
        var entry: (width: Int, height: Int, avcC: Data)?
    }

    private func parseMovie(_ moov: inout ByteCursor) throws -> VideoTrackInfo {
        var video: TrackHeader?
        var extendsDefaults: [UInt32: SampleDefaults] = [:]
        var movieTimescale: UInt32 = 0
        var movieDuration: UInt64 = 0
        try moov.forEachBox { type, body in
            switch type {
            case "mvhd":
                let version = try body.u8()
                try body.skip(3)
                try body.skip(version == 1 ? 16 : 8)
                movieTimescale = try body.u32()
                movieDuration = version == 1 ? try body.u64() : UInt64(try body.u32())
            case "trak":
                let header = try parseTrack(&body)
                if video == nil, header.isVideo, header.entry != nil { video = header }
            case "mvex":
                try body.forEachBox { type, box in
                    if type == "mehd" {
                        let version = try box.u8()
                        try box.skip(3)
                        movieDuration = version == 1 ? try box.u64() : UInt64(try box.u32())
                        return
                    }
                    guard type == "trex" else { return }
                    try box.skip(4)
                    let id = try box.u32()
                    try box.skip(4)
                    let duration = try box.u32()
                    let size = try box.u32()
                    let flags = try box.u32()
                    extendsDefaults[id] = SampleDefaults(
                        duration: duration > 0 ? duration : nil, size: size > 0 ? size : nil, flags: flags)
                }
            default:
                break
            }
        }
        guard let video, let entry = video.entry, video.timescale > 0 else {
            throw DemuxError.unsupported("no H.264 picture track in the header")
        }
        // Apple's media times count in 32-bit units.
        guard video.timescale <= Int(Int32.max) else { throw DemuxError.corrupt("a timescale of \(video.timescale)") }
        // A real lead-in is the encoder's start-up, a fraction of a second: a minute or more means the bytes are wrong.
        guard video.leadIn < Int64(video.timescale) * 60 else {
            throw DemuxError.corrupt("an edit that skips \(video.leadIn) units")
        }
        trackID = video.id
        defaults = extendsDefaults[video.id] ?? SampleDefaults()
        return VideoTrackInfo(
            timescale: video.timescale, width: entry.width, height: entry.height, avcC: entry.avcC,
            leadIn: video.leadIn,
            duration: movieTimescale > 0 && movieDuration > 0 && movieDuration != UInt64(UInt32.max)
                ? Double(movieDuration) / Double(movieTimescale) : nil)
    }

    private func parseTrack(_ trak: inout ByteCursor) throws -> TrackHeader {
        var header = TrackHeader()
        try trak.forEachBox { type, body in
            switch type {
            case "tkhd":
                let version = try body.u8()
                try body.skip(3)
                try body.skip(version == 1 ? 16 : 8)
                header.id = try body.u32()
            case "edts":
                try body.forEachBox { type, list in
                    guard type == "elst" else { return }
                    let version = try list.u8()
                    try list.skip(3)
                    let count = try list.u32()
                    for _ in 0..<min(count, 8) {
                        let mediaTime: Int64
                        if version == 1 {
                            try list.skip(8)
                            mediaTime = try list.i64()
                        } else {
                            try list.skip(4)
                            mediaTime = Int64(try list.i32())
                        }
                        try list.skip(4)
                        if mediaTime >= 0 {
                            header.leadIn = mediaTime
                            break
                        }
                    }
                }
            case "mdia":
                try body.forEachBox { type, media in
                    switch type {
                    case "mdhd":
                        let version = try media.u8()
                        try media.skip(3)
                        try media.skip(version == 1 ? 16 : 8)
                        header.timescale = Int(try media.u32())
                    case "hdlr":
                        try media.skip(8)
                        header.isVideo = try media.fourCC() == "vide"
                    case "minf":
                        try media.forEachBox { type, info in
                            guard type == "stbl" else { return }
                            try info.forEachBox { type, table in
                                guard type == "stsd" else { return }
                                header.entry = try parseSampleDescriptions(&table)
                            }
                        }
                    default:
                        break
                    }
                }
            default:
                break
            }
        }
        return header
    }

    private func parseSampleDescriptions(_ stsd: inout ByteCursor) throws -> (width: Int, height: Int, avcC: Data)? {
        try stsd.skip(8)
        var entry: (width: Int, height: Int, avcC: Data)?
        try stsd.forEachBox { type, body in
            guard entry == nil else { return }
            switch type {
            case "avc1", "avc3":
                // The visual sample entry: reserved and reference index, pre-defined fields, the size, then
                // resolution, frame count, compressor name, depth.
                try body.skip(8 + 16)
                let width = Int(try body.u16())
                let height = Int(try body.u16())
                try body.skip(50)
                var avcC: Data?
                try body.forEachBox { type, box in
                    if type == "avcC" { avcC = try box.rest() }
                }
                guard let avcC, !avcC.isEmpty else { throw DemuxError.unsupported("H.264 without its setup") }
                entry = (width, height, avcC)
            case "encv":
                throw DemuxError.unsupported("the picture is encrypted")
            default:
                break
            }
        }
        return entry
    }

    // MARK: Fragments (moof + mdat)

    private func parseFragment(_ moof: inout ByteCursor, moofStart: Int64) throws -> Fragment? {
        guard let trackID else { throw DemuxError.missingHeader }
        var result: Fragment?
        try moof.forEachBox { type, traf in
            guard type == "traf", result == nil else { return }
            var id: UInt32 = 0
            var local = defaults
            var baseDecodeTime: Int64 = 0
            var hasAbsoluteBase = false
            var runs: [Run] = []
            try traf.forEachBox { type, body in
                switch type {
                case "tfhd":
                    let flags = try body.u32() & 0xFF_FFFF
                    id = try body.u32()
                    if flags & 0x1 != 0 {
                        try body.skip(8)
                        hasAbsoluteBase = true
                    }
                    if flags & 0x2 != 0 { try body.skip(4) }
                    if flags & 0x8 != 0 { local.duration = try body.u32() }
                    if flags & 0x10 != 0 { local.size = try body.u32() }
                    if flags & 0x20 != 0 { local.flags = try body.u32() }
                case "tfdt":
                    let version = try body.u8()
                    try body.skip(3)
                    let base = version == 1 ? try body.u64() : UInt64(try body.u32())
                    guard base <= UInt64(latestMediaTime) else {
                        throw DemuxError.corrupt("a fragment that starts at \(base)")
                    }
                    baseDecodeTime = Int64(base)
                case "trun":
                    let word = try body.u32()
                    let version = word >> 24
                    let flags = word & 0xFF_FFFF
                    let count = Int(try body.u32())
                    guard count <= 1_000_000 else { throw DemuxError.corrupt("a run of \(count) samples") }
                    var dataOffset: Int64?
                    if flags & 0x1 != 0 { dataOffset = Int64(try body.i32()) }
                    let firstFlags: UInt32? = flags & 0x4 != 0 ? try body.u32() : nil
                    var samples: [Sample] = []
                    samples.reserveCapacity(count)
                    for index in 0..<count {
                        var sample = Sample(duration: local.duration, size: local.size, flags: local.flags, offset: 0)
                        if flags & 0x100 != 0 { sample.duration = try body.u32() }
                        if flags & 0x200 != 0 { sample.size = try body.u32() }
                        if flags & 0x400 != 0 { sample.flags = try body.u32() }
                        if index == 0, let firstFlags { sample.flags = firstFlags }
                        if flags & 0x800 != 0 {
                            let raw = try body.u32()
                            sample.offset = version == 0 ? Int64(raw) : Int64(Int32(bitPattern: raw))
                        }
                        samples.append(sample)
                    }
                    runs.append(Run(dataOffset: hasAbsoluteBase ? nil : dataOffset, samples: samples))
                default:
                    break
                }
            }
            guard id == trackID else { return }
            result = Fragment(moofStart: moofStart, baseDecodeTime: baseDecodeTime, runs: runs)
        }
        return result
    }

    private func extractSamples(_ payload: ByteCursor, payloadStart: Int64) throws -> [VideoSample] {
        guard let fragment else { return [] }
        self.fragment = nil
        var samples: [VideoSample] = []
        var time = fragment.baseDecodeTime
        var position = 0
        for run in fragment.runs {
            if let dataOffset = run.dataOffset {
                let start = fragment.moofStart + dataOffset - payloadStart
                guard start >= 0, start <= Int64(payload.remaining) else {
                    throw DemuxError.corrupt("a run starts outside its mdat")
                }
                position = Int(start)
            }
            samples.reserveCapacity(samples.count + run.samples.count)
            for sample in run.samples {
                guard let size = sample.size.map(Int.init), size <= payload.remaining - position else {
                    throw DemuxError.corrupt("a picture overruns its mdat")
                }
                let duration = Int(sample.duration ?? 0)
                if size > 0 {
                    var cursor = payload
                    try cursor.skip(position)
                    samples.append(VideoSample(
                        decodeTime: time, presentationOffset: sample.offset, duration: duration,
                        isSync: sample.flags & Self.nonSyncFlag == 0, data: try cursor.data(size)))
                }
                position += size
                time += Int64(duration)
                guard time <= latestMediaTime else { throw DemuxError.corrupt("a fragment that runs on past \(time)") }
            }
        }
        return samples
    }
}
