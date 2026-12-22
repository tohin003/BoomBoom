import AudioToolbox
import AVFoundation
import Synchronization

/// Hears the singing in a song: the system's own voice isolation, on the middle of the stereo picture, hop by hop.
/// Where that does not start, the middle itself with the drums left out stands in. Works on a queue of its own and only while
/// it is given sound.
final class VoiceFinder: @unchecked Sendable {
    /// Hops handed over at once: twice a second, as every start costs time of its own. Less than is known ahead.
    private static let batch = 100

    /// Sound that follows on from the last, not handed over yet. On the caller's thread.
    private var waiting: Piece?
    private let found = Mutex([SoundAhead.Voice]())
    let queue = DispatchQueue(label: "boom.voice", qos: .userInitiated)
    /// On `queue` only; made with the first sound.
    private lazy var isolation = VoiceIsolation()
    private var next: (stream: UInt64, hop: Int)?

    private struct Piece: Sendable {
        var stream: UInt64
        var first: Int
        var hops: [SoundHop]
        var middle: [Float]
        var end: Int { first + hops.count }
    }

    func add(stream: UInt64, first: Int, hops: [SoundHop], middle: [Float]) {
        if waiting?.stream == stream, waiting?.end == first {
            waiting?.hops += hops
            waiting?.middle += middle
        } else {
            waiting = Piece(stream: stream, first: first, hops: hops, middle: middle)
        }
        guard let piece = waiting, piece.hops.count >= Self.batch else { return }
        waiting = Piece(stream: stream, first: piece.end, hops: [], middle: [])
        queue.async { self.listen(to: piece) }
    }

    /// The voices found since the last call.
    func take() -> [SoundAhead.Voice] {
        found.withLock { found in
            defer { found = [] }
            return found
        }
    }

    private func listen(to piece: Piece) {
        let voice: SoundAhead.Voice
        if let isolation {
            if next?.stream != piece.stream || next?.hop != piece.first { isolation.begin(at: piece.first) }
            next = (piece.stream, piece.end)
            let first = isolation.nextHop
            voice = SoundAhead.Voice(stream: piece.stream, first: first, powers: isolation.powers(in: piece.middle))
        } else {
            voice = SoundAhead.Voice(stream: piece.stream, first: piece.first, powers: Self.held(piece.hops.map(\.center)))
        }
        found.withLock { $0.append(voice) }
    }

    /// What lasts: a drum is loud only after its hit, a voice before and after any moment in it.
    static func held(_ powers: [Float]) -> [Float] {
        func mean(_ range: Range<Int>) -> Float {
            let range = range.clamped(to: powers.indices)
            return range.isEmpty ? .infinity : powers[range].reduce(0, +) / Float(range.count)
        }
        return powers.indices.map { min(mean($0 - 14..<$0 - 4), mean($0 + 5..<$0 + 15)) }
    }
}

/// The system's voice isolation as a plain function of samples. One thread.
private final class VoiceIsolation {
    private static let block = 1024
    private let unit: AUAudioUnit
    private let render: AURenderBlock
    private let output: AVAudioPCMBuffer
    /// Frames that come out before the first one that went in.
    private let delay: Int
    private var stamp = AudioTimeStamp()

    /// The hop the next power belongs to.
    private(set) var nextHop = 0
    private var input: [Float] = []
    /// Frames still to drop, and the hop being added up.
    private var early = 0, sum: Float = 0, count = 0

    /// Nil where the system has none.
    init?() {
        let description = AudioComponentDescription(
            componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_AUSoundIsolation,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard let unit = try? AUAudioUnit(componentDescription: description),
              let format = AVAudioFormat(standardFormatWithSampleRate: PlaybackPipeline.sampleRate, channels: 1),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Self.block)),
              unit.inputBusses.count > 0, unit.outputBusses.count > 0
        else { return nil }
        do {
            try unit.inputBusses[0].setFormat(format)
            try unit.outputBusses[0].setFormat(format)
            unit.inputBusses[0].isEnabled = true
            unit.outputBusses[0].isEnabled = true
            unit.maximumFramesToRender = AUAudioFrameCount(Self.block)
            for parameter in unit.parameterTree?.allParameters ?? [] {
                switch parameter.address {
                case AUParameterAddress(kAUSoundIsolationParam_SoundToIsolate):
                    parameter.value = AUValue(kAUSoundIsolationSoundType_Voice)
                case AUParameterAddress(kAUSoundIsolationParam_WetDryMixPercent):
                    parameter.value = 100
                default: break
                }
            }
            try unit.allocateRenderResources()
        } catch { return nil }
        self.unit = unit
        self.output = output
        render = unit.renderBlock
        delay = Int((unit.latency * PlaybackPipeline.sampleRate).rounded())
        stamp.mFlags = .sampleTimeValid
    }

    deinit { unit.deallocateRenderResources() }

    /// What comes next does not follow on from the last, and starts with this hop.
    func begin(at hop: Int) {
        unit.reset()
        nextHop = hop
        input = []
        (early, sum, count) = (delay, 0, 0)
    }

    /// The voice's power in every hop that this sound completes.
    func powers(in sound: [Float]) -> [Float] {
        input += sound
        var powers: [Float] = [], used = 0
        while input.count - used >= Self.block {
            // What it could not work on counts as no voice.
            let samples = isolate(from: used) ? output.floatChannelData?[0] : nil
            used += Self.block
            for frame in 0..<Self.block {
                if early > 0 { early -= 1; continue }
                let sample = samples?[frame] ?? 0
                sum += sample * sample
                count += 1
                if count == SoundHop.frames {
                    powers.append(sum / Float(count))
                    (sum, count) = (0, 0)
                }
            }
        }
        input.removeFirst(used)
        nextHop += powers.count
        return powers
    }

    private func isolate(from start: Int) -> Bool {
        output.frameLength = AVAudioFrameCount(Self.block)
        var flags = AudioUnitRenderActionFlags()
        defer { stamp.mSampleTime += Double(Self.block) }
        return input.withUnsafeBufferPointer { input in
            render(&flags, &stamp, AUAudioFrameCount(Self.block), 0, output.mutableAudioBufferList) { _, _, frames, _, list in
                guard let source = input.baseAddress, Int(frames) <= Self.block,
                      let target = UnsafeMutableAudioBufferListPointer(list)[0].mData
                else { return kAudioUnitErr_TooManyFramesToProcess }
                memcpy(target, source + start, Int(frames) * MemoryLayout<Float>.size)
                return noErr
            } == noErr
        }
    }
}
