import AVFoundation
@testable import BoomAudio
import Foundation
import Testing
@testable import FeatureNotch

extension Sound {
    /// The sound as a song arrives from the network: AAC packets.
    func song() throws -> TrackBuffer {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Sound.rate, channels: 2))
        let aac = try #require(AVAudioFormat(settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Sound.rate, AVNumberOfChannelsKey: 2,
        ]))
        let encoder = try #require(AVAudioConverter(from: format, to: aac))
        encoder.bitRate = 256_000
        let input = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(left.count)))
        input.frameLength = input.frameCapacity
        let channels = try #require(input.floatChannelData)
        channels[0].update(from: left, count: left.count)
        channels[1].update(from: right, count: right.count)
        var packets: [AudioPacket] = [], isGiven = false, failure: NSError?
        while true {
            let output = AVAudioCompressedBuffer(format: aac, packetCapacity: 64, maximumPacketSize: encoder.maximumOutputPacketSize)
            let status = encoder.convert(to: output, error: &failure) { _, state in
                state.pointee = isGiven ? .endOfStream : .haveData
                defer { isGiven = true }
                return isGiven ? nil : input
            }
            if let failure { throw failure }
            let descriptions = try #require(output.packetDescriptions)
            for index in 0..<Int(output.packetCount) {
                let packet = descriptions[index]
                packets.append(AudioPacket(
                    decodeTime: Int64(packets.count) * 1024, duration: 1024,
                    data: Data(bytes: output.data + Int(packet.mStartOffset), count: Int(packet.mDataByteSize))))
            }
            if status != .haveData { break }
        }
        let buffer = TrackBuffer()
        buffer.setTrack(AudioTrackInfo(
            codec: .aac, timescale: Int(Sound.rate), sampleRate: Sound.rate, channels: 2, magicCookie: encoder.magicCookie ?? Data(),
            leadIn: Int64(encoder.primeInfo.leadingFrames), defaultPacketDuration: 1024))
        buffer.append(packets)
        buffer.seal()
        return buffer
    }
}

/// The whole path from a song's packets to the light, on a clock of its own: the real pipeline decodes, this pulls from
/// it as the hardware does (512 frames, asked for 12 ms before they are due) and steps the light once for each picture of a
/// screen, as the model does.
final class ListeningRoom {
    struct Picture {
        /// When it appears.
        var seen: Double
        var frame: LightFrame
    }

    /// 59.94 a second, so that the hits of a song in an even tempo fall anywhere between two pictures.
    static let picture = 1.001 / 60

    let pipeline = PlaybackPipeline()
    private lazy var scout = SoundScout(pipeline: pipeline)
    private(set) var signal = LightSignal()
    private(set) var pictures: [Picture] = []
    var latency = 0.0
    var volume: Float = 1
    /// The light is wanted and the player says it plays.
    var isOn = true
    /// How far a picture's tick may come early or late.
    var jitter = 0.008
    /// False while the audio engine is down.
    var isEngineRunning = true

    /// The time that the pictures and the hardware have come to.
    private(set) var now = 5_000.0
    private var due = 5_000.0
    private var isDrained = false
    private var chance = Noise()
    /// The moment at which the start of the song is heard (or would have been, after a jump), as last found.
    private(set) var songStart = 0.0

    deinit { pipeline.stop() }

    func load(_ buffer: TrackBuffer, at seconds: Double = 0) {
        pipeline.load(PipelineItem(buffer: buffer), at: seconds, autoplay: true)
        waitUntilSounding()
    }

    func seek(to seconds: Double) {
        pipeline.seek(to: seconds)
        waitUntilSounding()
    }

    /// What plays next, without a gap.
    func follow(with buffer: TrackBuffer) { pipeline.setNext(PipelineItem(buffer: buffer)) }

    func pause() {
        isOn = false
        pipeline.pause()
        for _ in 0..<2_000 where pipeline.isSounding { usleep(1_000) }
    }

    func play() {
        isOn = true
        pipeline.play()
        waitUntilSounding()
    }

    /// The decode thread works in real time; the clock here stands still meanwhile.
    func waitUntilSounding() {
        isDrained = false
        for _ in 0..<2_000 where !pipeline.isSounding || pipeline.decoded == nil { usleep(1_000) }
        #expect(pipeline.isSounding)
        // What is in hand after a start, before the first of it is heard.
        for _ in 0..<2 { show(at: now) }
    }

    func run(_ seconds: Double) {
        let end = now + seconds
        while now < end {
            pull(until: now + jitter * Double(chance.next()) + 0.0116)
            now += Self.picture
            show(at: now)
        }
    }

    /// The main thread is busy: the sound goes on, no picture is drawn.
    func stall(_ seconds: Double) {
        now += seconds
        pull(until: now)
    }

    private func show(at time: Double) {
        let heard = time + Self.picture / 2
        let elapsed = pictures.last.map { time - $0.seen } ?? Self.picture
        let sound = scout.listen(at: heard, latency: latency)
        // What works beside it does so in real time, and this clock runs faster: it waits.
        scout.loudness.queue.sync {}
        scout.voice.queue.sync {}
        _ = signal.step(
            sound, volume: volume, balance: 0, isOn: isOn, elapsed: min(elapsed, 0.25))
        pictures.append(Picture(seen: time, frame: signal.frame))
    }

    private func pull(until time: Double) {
        guard isEngineRunning else {
            due = max(due, time)
            return
        }
        withUnsafeTemporaryAllocation(of: Float.self, capacity: 1024) { samples in
            guard let left = samples.baseAddress else { return }
            while due <= time {
                waitForDecoder()
                let position = pipeline.position
                _ = pipeline.render(left: left, right: left + 512, frames: 512, at: due)
                if pipeline.position > position { songStart = due - position + latency }
                due += 512 / Sound.rate
            }
        }
    }

    /// Two seconds in hand, as there are in real life, or all there is.
    private func waitForDecoder() {
        var still = 0, last = 0
        while !isDrained, pipeline.isSounding, let count = pipeline.decoded?.frames.count, count < 96_000 {
            still = count == last ? still + 1 : 0
            last = count
            if still > 100 { isDrained = true }
            usleep(1_000)
        }
    }

    /// The moments (of the clock) at which one drum's number jumps up.
    func jumps(_ drum: KeyPath<LightFrame, Double>) -> [Double] {
        zip(pictures, pictures.dropFirst()).filter { $1.frame[keyPath: drum] > $0.frame[keyPath: drum] + 0.1 }.map(\.1.seen)
    }
}

/// How well jumps fit the moments they should have come at.
struct Fit {
    var expected = 0
    var found = 0
    var extra = 0
    /// Seconds from the sound to the picture.
    var offsets: [Double] = []

    init() {}

    init(_ jumps: [Double], to moments: [Double], within tolerance: Double = 0.03) {
        var left = jumps
        expected = moments.count
        for moment in moments {
            guard let nearest = left.indices.min(by: { abs(left[$0] - moment) < abs(left[$1] - moment) }),
                  abs(left[nearest] - moment) <= tolerance
            else { continue }
            found += 1
            offsets.append(left[nearest] - moment)
            left.remove(at: nearest)
        }
        extra = left.count
    }

    var recall: Double { Double(found) / Double(max(expected, 1)) }
    var extraShare: Double { Double(extra) / Double(max(expected, 1)) }
    /// The share of the found jumps that come within `limit` seconds of the sound.
    func share(within limit: Double) -> Double {
        Double(offsets.filter { abs($0) <= limit }.count) / Double(max(offsets.count, 1))
    }

    static func + (a: Fit, b: Fit) -> Fit {
        var sum = a
        sum.expected += b.expected
        sum.found += b.found
        sum.extra += b.extra
        sum.offsets += b.offsets
        return sum
    }

    var summary: String {
        let sorted = offsets.map { $0 * 1000 }.sorted()
        func at(_ part: Double) -> Double { sorted.isEmpty ? .nan : sorted[Int(part * Double(sorted.count - 1))] }
        return String(
            format: "%d of %d (%.1f %%), %d extra, jump %+.1f ms (%+.1f to %+.1f)", found, expected, recall * 100, extra,
            at(0.5), at(0.025), at(0.975))
    }
}
