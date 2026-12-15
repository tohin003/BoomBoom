#if os(macOS)
import AVFoundation
import BoomAudio
import CoreMedia
import Foundation

/// Puts a picture track on a display layer in step with the sound. It decodes from the last whole picture before
/// the listener's place, keeps a few seconds queued, and moves the layer's clock to the sound when the two drift
/// apart. The picture view calls `tick` ten times a second while it is on screen, and `stop` when it leaves.
@MainActor
public final class PictureFeeder {
    public enum Outcome: Equatable {
        case waiting
        /// The first picture is up.
        case shown
        /// No picture has arrived yet for the sound's place (after a seek or a stall): the cover should stand in.
        case missing
        /// The text is for the listener.
        case failed(String)
    }

    public let layer = AVSampleBufferDisplayLayer()
    private let clock: CMTimebase?
    /// What the layer is fed, in one value.
    private(set) var queue = Queue.idle
    /// For the trace: the largest gap between picture and sound since the last line (not counting jumps), the jumps,
    /// and when that line was.
    private var worstGap: TimeInterval = 0
    private var jumps = 0
    private var lastLine = Date.distantPast
    private let traces = UserDefaults.standard.bool(forKey: "BoomTrace")

    /// How far ahead pictures are queued.
    nonisolated static let lookAhead: TimeInterval = 3
    /// A drift smaller than this is left alone: correcting it would cost more than it shows.
    static let tolerance: TimeInterval = 0.035

    enum Queue {
        /// No picture track: before the first tick, and after `stop`.
        case idle
        /// A track, and nothing queued from it: no whole picture in hand at the listener's place.
        case waiting(PictureTrack)
        /// The track's pictures are being queued, from a whole picture on.
        case queuing(PictureTrack, Run)

        var track: PictureTrack? {
            switch self {
            case .idle: nil
            case .waiting(let track), .queuing(let track, _): track
            }
        }

        var run: Run? {
            if case .queuing(_, let run) = self { return run }
            return nil
        }
    }

    /// One run of pictures queued since the last start.
    struct Run: Equatable {
        /// The decode time of the last sample queued, and the one the next must have to follow without a break.
        var last: Int64
        var expected: Int64
        /// The sound's place the run was started for: pictures before it are decoded only to reach it, not shown.
        var hideBefore: TimeInterval
        /// Pictures are queued up to here; the renderer asks for more on its own while it can take them.
        var feedEnd: TimeInterval
        /// The latest presentation time queued; nil before the first picture.
        var queuedUntil: TimeInterval?
        /// A picture at or after `hideBefore` is queued.
        var hasCaughtUp = false
        /// The renderer is to call back as soon as it can take more.
        var isAsking = false

        /// From the whole picture decoded at `decodeTime`, for the sound's place `place`.
        init(from decodeTime: Int64, place: TimeInterval) {
            last = decodeTime - 1
            expected = decodeTime
            hideBefore = place
            feedEnd = place + PictureFeeder.lookAhead
        }

        /// The run once `sample`, shown at `shownAt` for `frame` seconds, is queued.
        func queued(_ sample: VideoSample, shownAt: TimeInterval, frame: TimeInterval) -> Run {
            var next = self
            next.last = sample.decodeTime
            next.expected = sample.decodeTime + Int64(sample.duration)
            next.queuedUntil = max(queuedUntil ?? shownAt, shownAt)
            if shownAt + frame > hideBefore { next.hasCaughtUp = true }
            return next
        }

        /// True when the queue must start afresh from a whole picture: a jump (a seek, the next stretch of a song's
        /// video), or pictures that fell behind the sound. A small drift only moves the clock.
        func mustRestart(clock: TimeInterval, target: TimeInterval) -> Bool {
            let gap = clock - target
            let fellBehind = hasCaughtUp && (queuedUntil.map { $0 < target - 0.25 } ?? false)
            return gap > 0.1 || gap < -1 || fellBehind
        }
    }

    public init() {
        var made: CMTimebase?
        CMTimebaseCreateWithSourceClock(
            allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &made)
        clock = made
        layer.controlTimebase = made
        layer.videoGravity = .resizeAspect
    }

    /// Seconds on the layer's clock: the moment of the video it shows.
    public var clockTime: TimeInterval {
        clock.map { CMTimebaseGetTime($0).seconds } ?? 0
    }

    /// Moves the picture on: `target` is the moment of the video that matches the sound heard now (nil: the video
    /// has nothing for this moment, so the picture holds), `playing` whether the sound moves.
    public func tick(_ track: PictureTrack, at target: TimeInterval?, playing: Bool) -> Outcome {
        let renderer = layer.sampleBufferRenderer
        if let failure = track.failure { return .failed(failure) }
        if renderer.status == .failed {
            BoomTrace.note("video picture failed to decode: \(renderer.error.map { "\($0)" } ?? "-")")
            return .failed(PictureTrack.unavailable)
        }
        if track !== queue.track {
            // The next track's video: the last picture of the one before must not count as its first.
            stopAsking()
            queue = .waiting(track)
            renderer.flush(removingDisplayedImage: true, completionHandler: nil)
        }
        guard let clock, track.format != nil, let target else {
            setRate(0)
            return isShowing ? .shown : .waiting
        }
        let gap = clockTime - target
        var traced: TimeInterval?
        if var run = queue.run, !run.mustRestart(clock: clockTime, target: target) {
            worstGap = max(worstGap, abs(gap))
            if abs(gap) > Self.tolerance {
                CMTimebaseSetTime(clock, time: CMTime(seconds: target, preferredTimescale: 90_000))
            }
            run.feedEnd = target + Self.lookAhead
            queue = .queuing(track, run)
            traced = gap
        } else {
            if queue.run != nil { jumps += 1 }
            start(track, at: target)
        }
        setRate(playing ? 1 : 0)
        feed()
        trace(target: target, gap: traced, playing: playing)
        guard queue.run != nil else { return .missing }
        return isShowing ? .shown : .waiting
    }

    /// A picture of this track, queued to be seen, is up.
    private var isShowing: Bool { queue.run?.hasCaughtUp == true && layer.isReadyForDisplay }

    /// Lets go of the queued and decoded pictures (the view has left the screen).
    public func stop() {
        setRate(0)
        stopAsking()
        layer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        queue = .idle
    }

    /// Starts the queue afresh at the last whole picture before `target`; with none in hand there, nothing is queued.
    private func start(_ track: PictureTrack, at target: TimeInterval) {
        guard let clock else { return }
        let index = track.startIndex(at: target)
        // Only when something was queued. The picture on screen stays until the new one is decoded; with none in
        // hand for this place it goes, so that it cannot show out of step when the cover gives way again.
        if queue.run != nil {
            stopAsking()
            layer.sampleBufferRenderer.flush(removingDisplayedImage: index == nil, completionHandler: nil)
        }
        CMTimebaseSetTime(clock, time: CMTime(seconds: target, preferredTimescale: 90_000))
        queue = index.map { .queuing(track, Run(from: track.samples[$0].decodeTime, place: target)) } ?? .waiting(track)
    }

    /// Queues the pictures that follow the last one queued, without a break, up to the run's `feedEnd`. While the
    /// renderer cannot take more, it is asked to call back as soon as it can (pictures decoded only to reach a later
    /// one go through far faster than ten times a second); with nothing more to queue now, it is told to stop asking.
    private func feed() {
        guard case .queuing(let track, var run) = queue else { return }
        let renderer = layer.sampleBufferRenderer
        var index = track.firstIndex(atOrAfter: run.last + 1)
        var isFull = false
        while index < track.samples.count {
            guard renderer.isReadyForMoreMediaData else {
                isFull = true
                break
            }
            let sample = track.samples[index]
            // The next picture is still on its way.
            guard abs(sample.decodeTime - run.expected) <= track.touching else { break }
            let shownAt = track.presentationSeconds(of: sample)
            guard shownAt <= run.feedEnd else { break }
            let frame = Double(sample.duration) / Double(track.info?.timescale ?? 1)
            guard let buffer = track.sampleBuffer(sample, hidden: shownAt + frame <= run.hideBefore) else { break }
            renderer.enqueue(buffer)
            run = run.queued(sample, shownAt: shownAt, frame: frame)
            index += 1
        }
        queue = .queuing(track, run)
        if !isFull { return stopAsking() }
        guard !run.isAsking else { return }
        run.isAsking = true
        queue = .queuing(track, run)
        renderer.requestMediaDataWhenReady(on: .main) { [weak self] in
            MainActor.assumeIsolated { self?.feed() }
        }
    }

    private func stopAsking() {
        guard case .queuing(let track, var run) = queue, run.isAsking else { return }
        run.isAsking = false
        queue = .queuing(track, run)
        layer.sampleBufferRenderer.stopRequestingMediaData()
    }

    private func setRate(_ rate: Float64) {
        guard let clock, CMTimebaseGetRate(clock) != rate else { return }
        CMTimebaseSetRate(clock, rate: rate)
    }

    /// With `-BoomTrace 1`, twice a second: the sound's moment and the picture's clock before this tick's
    /// correction (after it, when the queue was started afresh: `gap=jump`), the largest gap since the last line, and
    /// how far ahead pictures are queued.
    private func trace(target: TimeInterval, gap: TimeInterval?, playing: Bool) {
        guard traces, Date().timeIntervalSince(lastLine) >= 0.5 else { return }
        lastLine = Date()
        print(String(
            format: "BOOM video sound=%.3f picture=%.3f gap=%@ worst=%.3f jumps=%d queued=%.1f playing=%d ready=%d",
            target, gap.map { target + $0 } ?? clockTime, gap.map { String(format: "%+.3f", $0) } ?? "jump", worstGap,
            jumps, max(0, (queue.run?.queuedUntil ?? target) - target), playing ? 1 : 0, layer.isReadyForDisplay ? 1 : 0))
        worstGap = 0
        jumps = 0
    }
}
#endif
