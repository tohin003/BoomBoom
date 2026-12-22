import CBoomAudio
import Foundation
import Synchronization

/// Five milliseconds of sound, measured: what the light that follows the music is worked out from. Mean powers.
public struct SoundHop: Sendable, Equatable {
    /// 35 to 120 Hz: a kick's body.
    public var low: Float = 0
    /// 150 to 400 Hz: a snare's body.
    public var body: Float = 0
    /// 2 to 6 kHz: a snare's or a clap's noise.
    public var crack: Float = 0
    /// Above 7 kHz: hats and cymbals.
    public var top: Float = 0
    /// Each side, weighted as the ear hears loudness.
    public var left: Float = 0
    public var right: Float = 0
    /// `barCount` bands from 30 Hz to 13 kHz, in equal steps of pitch.
    public var bars: [Float] = Array(repeating: 0, count: SoundHop.barCount)
    /// `toneCount` narrow bands from 40 Hz to 14 kHz, in equal steps of pitch.
    public var tones: [Float] = Array(repeating: 0, count: SoundHop.toneCount)
    /// 250 Hz to 4 kHz, what both sides share less what they do not: where a voice usually is.
    public var center: Float = 0

    public init() {}

    public static let duration: TimeInterval = 0.005
    public static let frames = Int(BOOM_HOP_FRAMES)
    public static let barCount = Int(BOOM_HOP_BARS)
    public static let toneCount = Int(BOOM_HOP_TONES)

    init(_ raw: BoomHop) {
        (low, body, crack, top, left, right) = (raw.low, raw.body, raw.crack, raw.top, raw.left, raw.right)
        center = raw.center
        bars = withUnsafeBytes(of: raw.bars) { Array($0.bindMemory(to: Float.self)) }
        tones = withUnsafeBytes(of: raw.tones) { Array($0.bindMemory(to: Float.self)) }
    }
}

/// Measures 48 kHz sound hop after hop.
public final class SoundBands {
    private let raw: OpaquePointer

    public init() {
        guard let raw = boom_bands_create() else { fatalError("no memory for the light's filters") }
        self.raw = raw
    }

    deinit { boom_bands_destroy(raw) }

    /// Forgets the sound so far: what comes next does not follow on from it.
    public func reset() { boom_bands_reset(raw) }

    /// The whole hops in `left` and `right`; a rest shorter than a hop is left out.
    public func measure(left: UnsafeBufferPointer<Float>, right: UnsafeBufferPointer<Float>) -> [SoundHop] {
        let count = min(left.count, right.count) / SoundHop.frames
        guard count > 0, let left = left.baseAddress, let right = right.baseAddress else { return [] }
        return withUnsafeTemporaryAllocation(of: BoomHop.self, capacity: count) { hops in
            guard let base = hops.baseAddress else { return [] }
            boom_bands_measure(raw, left, right, UInt32(count), base)
            return hops.prefix(count).map(SoundHop.init)
        }
    }
}

/// What a listener that follows the sound is told on each call: the hops decoded since the last one, most of them
/// still to be heard, and where the ear is among them.
public struct SoundAhead: Sendable {
    /// Hops that follow one another in one uninterrupted stream of sound. A jump or a new song begins another stream; a
    /// song that joins on without a gap does not.
    public struct Run: Sendable {
        public var stream: UInt64
        /// The first hop's number in the stream.
        public var first: Int
        public var hops: [SoundHop]

        public init(stream: UInt64, first: Int, hops: [SoundHop]) {
            (self.stream, self.first, self.hops) = (stream, first, hops)
        }
    }

    public struct Ear: Sendable, Equatable {
        public var stream: UInt64
        /// Hops from the start of the stream.
        public var place: Double
        /// The loudest passages of the song heard here, as far as it has arrived. Nil until they are known.
        public var loudest: Peaks?

        public init(stream: UInt64, place: Double, loudest: Peaks?) {
            (self.stream, self.place, self.loudest) = (stream, place, loudest)
        }
    }

    /// What a song reaches where it is loudest, as mean powers.
    public struct Peaks: Sendable, Equatable {
        /// The whole sound, weighted as the ear hears loudness: its mean.
        public var power: Float
        /// Each of `SoundHop.tones`: the most it holds for 20 ms.
        public var tones: [Float]

        public init(power: Float, tones: [Float]) {
            (self.power, self.tones) = (power, tones)
        }

        public init(of hops: ArraySlice<SoundHop>) {
            power = hops.reduce(0) { $0 + $1.left + $1.right } / Float(2 * max(hops.count, 1))
            tones = Array(repeating: 0, count: SoundHop.toneCount)
            for start in stride(from: hops.startIndex, to: hops.endIndex - 3, by: 2) {
                for tone in tones.indices {
                    tones[tone] = max(tones[tone], hops[start..<start + 4].reduce(0) { $0 + $1.tones[tone] } / 4)
                }
            }
        }
    }

    /// The singing alone: its power in each hop from number `first` of a stream on.
    public struct Voice: Sendable {
        public var stream: UInt64
        public var first: Int
        public var powers: [Float]

        public init(stream: UInt64, first: Int, powers: [Float]) {
            (self.stream, self.first, self.powers) = (stream, first, powers)
        }
    }

    public var run: Run?
    /// The voices found since the last call. They come a little after the hops they belong to.
    public var voices: [Voice]
    /// Nil while nothing is heard.
    public var ear: Ear?

    public init(run: Run? = nil, voices: [Voice] = [], ear: Ear? = nil) {
        (self.run, self.voices, self.ear) = (run, voices, ear)
    }
}

/// Reads the pipeline's decoded sound before it is heard, and knows from the render thread's marks which moment of it
/// reaches the ear when. Does nothing unless asked. One thread.
public final class SoundScout {
    /// How far past what the render thread has taken the hops reach: enough to judge each hit against what follows it, and for a
    /// caller that stalls to miss nothing.
    static let reach = 1.5
    /// At most this much sound is measured in one call: all of the reach at once after a jump, so that its first hits are found.
    static let hopsPerCall = 320
    /// Less than this waits for the next call: ten times a second is often enough so far ahead.
    static let fewestHops = 20
    /// How far past the last mark the ear is taken to go on: the hardware asks for its next buffer only a moment
    /// before it is due, and a picture is worked out for a moment later still.
    static let overrun = 0.05

    private let pipeline: PlaybackPipeline
    let loudness = SongLoudness()
    private let bands = SoundBands()
    let voice = VoiceFinder()
    /// The next hop to measure, and of which ring.
    private var next: (ring: UInt64, hop: Int)?
    private var stretches: [Stretch] = []

    /// Frames of one ring that reach the output device one after another without a break.
    private struct Stretch {
        var ring: UInt64
        /// The frame after the last, and when it reaches the device.
        var endFrame: UInt64
        var endTime: TimeInterval
        var frames: Int

        mutating func join(_ mark: BoomMark) -> Bool {
            guard mark.ring == ring, mark.frame == endFrame, abs(mark.time - endTime) < 0.004 else { return false }
            self = Stretch(mark, after: frames)
            return true
        }

        /// Placed by its newest mark, so that the two clocks never drift apart.
        init(_ mark: BoomMark, after frames: Int = 0) {
            ring = mark.ring
            endFrame = mark.frame + UInt64(mark.frames)
            endTime = mark.time + Double(mark.frames) / PlaybackPipeline.sampleRate
            self.frames = frames + Int(mark.frames)
        }
    }

    public init(pipeline: PlaybackPipeline) {
        self.pipeline = pipeline
    }

    /// The sound around `time` (seconds of the host clock), for sound that is heard `latency` seconds after it reaches
    /// the device.
    public func listen(at time: TimeInterval, latency: TimeInterval) -> SoundAhead {
        SoundAhead(run: measure(), voices: voice.take(), ear: ear(at: time - latency))
    }

    private func measure() -> SoundAhead.Run? {
        guard let (ring, decoded) = pipeline.decoded else { return nil }
        // Gone through before it is heard, so that a song's first moment is measured against the whole of it.
        if let coming = pipeline.song(ring: ring, frame: decoded.upperBound) { _ = loudness.loudest(of: coming.buffer) }
        let size = UInt64(SoundHop.frames)
        // One hop on from what the render thread has taken, as it takes more meanwhile.
        let earliest = Int(decoded.lowerBound / size) + 4
        var first = earliest
        if let next, next.ring == ring, next.hop * SoundHop.frames >= decoded.lowerBound {
            first = next.hop
        } else {
            if decoded.lowerBound == 0 { first = 0 }
            bands.reset()
        }
        let reach = Int((Double(decoded.lowerBound) / PlaybackPipeline.sampleRate + Self.reach) / SoundHop.duration)
        let count = min(Int(decoded.upperBound / size) - first, reach - first, Self.hopsPerCall)
        guard count >= Self.fewestHops else { return nil }
        let frames = count * SoundHop.frames
        let hops: [SoundHop]? = withUnsafeTemporaryAllocation(of: Float.self, capacity: 2 * frames) { samples in
            guard let left = samples.baseAddress else { return nil }
            let right = left + frames
            guard pipeline.peek(ring: ring, from: UInt64(first) * size, frames: frames, left: left, right: right)
            else { return nil }
            let hops = bands.measure(
                left: UnsafeBufferPointer(start: left, count: frames),
                right: UnsafeBufferPointer(start: right, count: frames))
            voice.add(stream: ring, first: first, hops: hops, middle: (0..<frames).map { 0.5 * (left[$0] + right[$0]) })
            return hops
        }
        guard let hops else {
            // The render thread got there first: start again from where it is on the next call.
            next = nil
            return nil
        }
        next = (ring, first + count)
        return SoundAhead.Run(stream: ring, first: first, hops: hops)
    }

    private func ear(at time: TimeInterval) -> SoundAhead.Ear? {
        pipeline.takeMarks { mark in
            if stretches.isEmpty || !stretches[stretches.count - 1].join(mark) { stretches.append(Stretch(mark)) }
        }
        stretches.removeAll { $0.endTime < time - 1 }
        let isSounding = pipeline.isSounding
        for (index, stretch) in stretches.enumerated().reversed() {
            let isLast = index == stretches.count - 1
            let frame = Double(stretch.endFrame) - (stretch.endTime - time) * PlaybackPipeline.sampleRate
            guard frame >= Double(stretch.endFrame) - Double(stretch.frames),
                  time < stretch.endTime + (isLast && isSounding ? Self.overrun : 0)
            else { continue }
            let song = pipeline.song(ring: stretch.ring, frame: UInt64(frame))
            let loudest = song.flatMap { song in
                loudness.loudest(of: song.buffer).map { peaks in
                    let gain = song.gain * song.gain
                    return SoundAhead.Peaks(power: peaks.power * gain, tones: peaks.tones.map { $0 * gain })
                }
            }
            return SoundAhead.Ear(stream: stretch.ring, place: frame / Double(SoundHop.frames), loudest: loudest)
        }
        return nil
    }
}

/// How loud a song's loudest passages are, from one second in every four of what has arrived of it: known long before
/// they are heard, for about a thousandth of the song's length in work. Any thread.
final class SongLoudness: Sendable {
    /// Seconds between the moments listened to, and how much is heard at each.
    private static let spacing = 4.0
    private static let listening = 1.0

    private struct Song {
        weak var buffer: TrackBuffer?
        /// What each moment heard so far reaches, by its number.
        var moments: [Int: SoundAhead.Peaks] = [:]
        /// Packets held when it was last gone through; nil while it is being gone through.
        var seen: Int? = 0
        var loudest: SoundAhead.Peaks?
    }

    private let songs = Mutex([ObjectIdentifier: Song]())
    let queue = DispatchQueue(label: "boom.loudness", qos: .utility)

    /// What one moment in ten reaches or passes. Has more of the song gone through when more has arrived.
    func loudest(of buffer: TrackBuffer) -> SoundAhead.Peaks? {
        let id = ObjectIdentifier(buffer), held = buffer.heldPacketCount
        let (loudest, isDue) = songs.withLock { songs -> (SoundAhead.Peaks?, Bool) in
            songs = songs.filter { $0.value.buffer != nil }
            var song = songs[id] ?? Song(buffer: buffer)
            // Again after each hundred packets (two seconds or so) more.
            let isDue = song.seen.map { held >= $0 + 100 } ?? false
            if isDue { song.seen = nil }
            songs[id] = song
            return (song.loudest, isDue)
        }
        if isDue { queue.async { self.goThrough(buffer, id: id, held: held) } }
        return loudest
    }

    private func goThrough(_ buffer: TrackBuffer, id: ObjectIdentifier, held: Int) {
        var moments = songs.withLock { $0[id]?.moments } ?? [:]
        if let info = buffer.info, let decoder = try? PacketDecoder(track: info),
           decoder.outputFormat.sampleRate > 0 {
            let packet = Double(decoder.framesPerPacket) / decoder.outputFormat.sampleRate
            let length = Int((Self.listening / packet).rounded()) + decoder.prerollPackets
            let last = Int(Double(buffer.expectedPacketCount ?? held) * packet / Self.spacing)
            for moment in 0...max(0, last) where moments[moment] == nil {
                let first = Int(Double(moment) * Self.spacing / packet)
                let packets = buffer.packets(from: first, limit: length)
                guard packets.count == length else { continue }
                decoder.reset()
                guard let sound = try? decoder.decode(packets), let channels = sound.floatChannelData else { continue }
                let skipped = decoder.prerollPackets * decoder.framesPerPacket
                let frames = Int(sound.frameLength) - skipped
                guard frames > 0 else { continue }
                let right = sound.format.channelCount > 1 ? channels[1] : channels[0]
                moments[moment] = SoundAhead.Peaks(of: SoundBands().measure(
                    left: UnsafeBufferPointer(start: channels[0] + skipped, count: frames),
                    right: UnsafeBufferPointer(start: right + skipped, count: frames))[...])
            }
        }
        func usual(_ value: (SoundAhead.Peaks) -> Float) -> Float {
            let sorted = moments.values.map(value).sorted()
            return sorted[sorted.count * 9 / 10]
        }
        let loudest = moments.isEmpty ? nil : SoundAhead.Peaks(
            power: usual(\.power), tones: (0..<SoundHop.toneCount).map { tone in usual { $0.tones[tone] } })
        songs.withLock { songs in
            songs[id]?.moments = moments
            songs[id]?.seen = held
            songs[id]?.loudest = loudest
        }
    }}
