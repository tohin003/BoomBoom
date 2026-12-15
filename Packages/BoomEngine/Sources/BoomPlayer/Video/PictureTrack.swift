import BoomAudio
import CoreMedia
import Foundation

/// One video's picture on its way in (the Mac's video mode): the H.264 samples the hidden tab's player fetched, kept
/// in decode order, and which stretches of the video they cover. The capture broker fills it; the picture view reads
/// it. Only the stretch around the listener's place is kept (`keptBehind`, `keptAhead`), so what it holds is bounded
/// whatever the video's length. It lives only while the picture is wanted on screen, or for a short while after.
@MainActor
public final class PictureTrack {
    public let videoId: String
    public private(set) var info: VideoTrackInfo?
    /// What the decoder needs to read the samples. Made with the header.
    public private(set) var format: CMVideoFormatDescription?
    /// In decode order, each decode time once.
    public private(set) var samples: [VideoSample] = []
    /// Set when the picture cannot be had. The text is for the listener.
    public private(set) var failure: String?
    /// The video's length as the player's answer states it.
    private var expectedSeconds: Double?
    /// The stretches in hand, in timeline units, sorted and apart from each other.
    private var covered: [Range<Int64>] = []
    /// The end of the latest picture that has arrived, kept or not; once the stream's last segment has arrived
    /// (`sealedEnd`), where the stream ends. Both in timeline units.
    private var latestEnd: Int64 = 0
    private var sealedEnd: Int64?
    /// The moment of the video the listener is at: what is kept and fetched is counted from here.
    public private(set) var place: TimeInterval = 0
    /// Called when samples arrive, the header is read, or the picture fails.
    var onUpdate: (@MainActor () -> Void)?

    /// What the listener reads when the picture cannot be had, whatever the reason: the sound goes on regardless.
    public static let unavailable = "The video isn't available right now."

    /// Seconds of picture kept behind the listener's place (a step back, and the whole picture the stretch at the
    /// place is decoded from) and ahead of it. A fetch fills `fetchedAhead`, so that the picture never waits; what the
    /// page's player appends beyond the place it was moved to, which it does not send again, is kept up to
    /// `keptAhead`. Whatever lies outside is dropped when it arrives or when the listener moves on: at most 130 s of
    /// picture, about 11 MB at 480 lines (the 0.7 Mbit/s stream the player picks), for a video of any length.
    public static let keptBehind: TimeInterval = 10
    public static let fetchedAhead: TimeInterval = 60
    public static let keptAhead: TimeInterval = 120
    /// Decode times beyond this (about a hundred years at 90 kHz) cannot be real; samples claiming them are dropped.
    static let latestTime: Int64 = 1 << 48

    public init(videoId: String) {
        self.videoId = videoId
    }

    /// Breaks between samples shorter than this count as touching (rounding in the stream's own times).
    private var tolerance: Int64 { Int64((info?.timescale ?? 1000) / 10) }

    var sampleCount: Int { samples.count }
    /// Pictures that have arrived within the kept stretch, ever. Unlike `sampleCount`, which falls as the listener
    /// moves on, it grows only while the page fetches what is wanted.
    private(set) var arrived = 0

    func setTrack(_ info: VideoTrackInfo) {
        guard self.info == nil else { return }
        let extensions = [kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: ["avcC": info.avcC]]
        var made: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(
            allocator: nil, codecType: kCMVideoCodecType_H264, width: Int32(info.width), height: Int32(info.height),
            extensions: extensions as CFDictionary, formatDescriptionOut: &made)
        guard status == noErr, let made else {
            fail(Self.unavailable)
            return
        }
        self.info = info
        format = made
        onUpdate?()
    }

    func setDuration(_ seconds: Double) {
        expectedSeconds = seconds
    }

    /// The listener is at this moment of the video: what is now outside the kept stretch is let go.
    func setPlace(_ seconds: TimeInterval) {
        place = seconds.isFinite ? max(0, seconds) : 0
        trim()
    }

    /// Adds samples, in any order; ones already in hand, and ones outside the kept stretch, are left out.
    func append(_ incoming: [VideoSample]) {
        guard info != nil, !incoming.isEmpty else { return }
        for sample in incoming
        where (0...Self.latestTime).contains(sample.decodeTime) && (0...Int(UInt32.max)).contains(sample.duration) {
            latestEnd = max(latestEnd, sample.decodeTime + Int64(max(sample.duration, 1)))
            let at = insertionIndex(of: sample.decodeTime)
            if at < samples.count, samples[at].decodeTime == sample.decodeTime { continue }
            samples.insert(sample, at: at)
            cover(sample.decodeTime..<(sample.decodeTime + Int64(max(sample.duration, 1))))
            let kept = units(place - Self.keptBehind)...units(place + Self.keptAhead)
            if kept.contains(sample.decodeTime) { arrived += 1 }
        }
        trim()
        onUpdate?()
    }

    /// Drops the samples outside the kept stretch around the listener's place. The first one kept is a whole
    /// picture, so that every picture kept can be decoded.
    private func trim() {
        guard info != nil, !samples.isEmpty else { return }
        var start = insertionIndex(of: units(place - Self.keptBehind))
        if let whole = samples[..<start].lastIndex(where: \.isSync) { start = whole }
        let end = insertionIndex(of: units(place + Self.keptAhead) + 1)
        guard start > 0 || end < samples.count else { return }
        guard start < end else {
            samples = []
            covered = []
            return
        }
        let kept = samples[start].decodeTime..<(samples[end - 1].decodeTime + Int64(max(samples[end - 1].duration, 1)))
        samples = Array(samples[start..<end])
        covered = covered.compactMap { range in
            let clipped = range.clamped(to: kept)
            return clipped.isEmpty ? nil : clipped
        }
    }

    func seal() {
        sealedEnd = latestEnd
    }

    func fail(_ message: String) {
        guard failure == nil else { return }
        failure = message
        onUpdate?()
    }

    // MARK: Time

    /// The video's length in seconds, when known.
    public var duration: TimeInterval? {
        expectedSeconds ?? info?.duration
    }

    /// Seconds on the stream's timeline to the moment a picture is shown (its presentation time, less the edit).
    public func presentationSeconds(of sample: VideoSample) -> TimeInterval {
        guard let info else { return 0 }
        return (Double(sample.decodeTime) + Double(sample.presentationOffset) - Double(info.leadIn)) / Double(info.timescale)
    }

    /// Seconds into the video as decode times, in timeline units. Coverage is counted in decode times: within a
    /// frame or two of the presentation times, which is close enough to decide what to fetch. A length from the
    /// network can be absurd: the answer stays within what the timeline can hold.
    private func units(_ seconds: TimeInterval) -> Int64 {
        guard let info else { return 0 }
        let units = (seconds * Double(info.timescale)).rounded()
        guard !units.isNaN else { return 0 }
        return Int64(min(max(units, -Double(Self.latestTime)), Double(Self.latestTime)))
    }

    private func seconds(_ units: Int64) -> TimeInterval {
        guard let info else { return 0 }
        return Double(units) / Double(info.timescale)
    }

    /// The first moment from the listener's place up to `ahead` seconds on (or the video's end, if sooner) whose
    /// picture is not in hand; nil when all of it is.
    func firstGap(within ahead: TimeInterval) -> TimeInterval? {
        // Nothing in hand yet: what is missing first is the listener's place.
        guard let info else { return place }
        var end = units(place + ahead)
        // The stated length is whole seconds: the stream may end up to a second either side of it.
        if let duration { end = min(end, units(duration) - Int64(info.timescale / 2)) }
        if let sealedEnd { end = min(end, sealedEnd) }
        var time = units(place)
        for range in covered where range.upperBound + tolerance > time {
            if range.lowerBound > time + tolerance { break }
            time = max(time, range.upperBound)
        }
        return time < end ? seconds(time) : nil
    }

    /// True when pictures are missing between the listener's place and `ahead` seconds on.
    func isMissing(within ahead: TimeInterval) -> Bool {
        firstGap(within: ahead) != nil
    }

    /// The index of the first sample decoded at or after `decodeTime` (the count when there is none).
    public func firstIndex(atOrAfter decodeTime: Int64) -> Int {
        insertionIndex(of: decodeTime)
    }

    /// Two decode times closer than this count as the same moment: the samples between them follow without a break.
    public var touching: Int64 { tolerance }

    /// A sample ready for the decoder, on the video's own timeline less the edit. `hidden`: decoded only to reach a
    /// later picture, never shown.
    public func sampleBuffer(_ sample: VideoSample, hidden: Bool) -> CMSampleBuffer? {
        guard let info, let format, !sample.data.isEmpty else { return nil }
        let length = sample.data.count
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: length, blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil, offsetToData: 0, dataLength: length, flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &block) == noErr, let block
        else { return nil }
        let copied = sample.data.withUnsafeBytes { bytes in
            CMBlockBufferReplaceDataBytes(
                with: bytes.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: length)
        }
        guard copied == noErr else { return nil }
        let scale = CMTimeScale(info.timescale)
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: CMTimeValue(sample.duration), timescale: scale),
            presentationTimeStamp: CMTime(value: sample.decodeTime + sample.presentationOffset - info.leadIn, timescale: scale),
            decodeTimeStamp: CMTime(value: sample.decodeTime - info.leadIn, timescale: scale))
        var size = length
        var made: CMSampleBuffer?
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size,
            sampleBufferOut: &made) == noErr, let made
        else { return nil }
        if !sample.isSync || hidden,
           let attachments = CMSampleBufferGetSampleAttachmentsArray(made, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let marks = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            if !sample.isSync {
                CFDictionarySetValue(
                    marks, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                    Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            }
            if hidden {
                CFDictionarySetValue(
                    marks, Unmanaged.passUnretained(kCMSampleAttachmentKey_DoNotDisplay).toOpaque(),
                    Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            }
        }
        return made
    }

    /// Where `decodeTime` goes among the samples.
    private func insertionIndex(of decodeTime: Int64) -> Int {
        var low = 0, high = samples.count
        while low < high {
            let middle = (low + high) / 2
            if samples[middle].decodeTime < decodeTime { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// The sample to start decoding from to show the picture at `seconds`: the last sync sample at or before it.
    /// Nil when the pictures there are not in hand.
    public func startIndex(at seconds: TimeInterval) -> Int? {
        guard info != nil, !samples.isEmpty else { return nil }
        var index = min(insertionIndex(of: units(seconds) + 1), samples.count) - 1
        // The last picture before that moment must reach it: one that ends well before it belongs to a stretch
        // the listener has passed.
        guard index >= 0, samples[index].decodeTime + Int64(samples[index].duration) + tolerance >= units(seconds)
        else { return nil }
        while index > 0, !samples[index].isSync, isContinuous(at: index) { index -= 1 }
        guard samples[index].isSync else { return nil }
        return index
    }

    /// True when the sample at `index` follows the one before it without a break.
    public func isContinuous(at index: Int) -> Bool {
        guard index > 0, index < samples.count else { return index == 0 }
        let before = samples[index - 1]
        return samples[index].decodeTime - (before.decodeTime + Int64(before.duration)) <= tolerance
    }

    private func cover(_ range: Range<Int64>) {
        var merged = range
        covered.removeAll { other in
            guard other.lowerBound <= merged.upperBound + tolerance, merged.lowerBound <= other.upperBound + tolerance
            else { return false }
            merged = min(merged.lowerBound, other.lowerBound)..<max(merged.upperBound, other.upperBound)
            return true
        }
        let at = covered.firstIndex { $0.lowerBound > merged.lowerBound } ?? covered.count
        covered.insert(merged, at: at)
    }
}
