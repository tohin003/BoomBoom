import BoomDesign
import BoomPlayer
import SwiftUI

// The only views besides the spectrum that read `LevelMeter`. It changes thirty times a second; anything that reads it
// redraws that often, so each is its own small view and the screen around them never touches it.

/// Left and right output, −60…0 dBFS: the average (RMS) level solid, the peak lighter, a mark that holds the peak. Past
/// full scale the end of the bar turns red.
struct SoundOutputMeters: View {
    let meter: LevelMeter

    var body: some View {
        let channels = [
            Channel(name: "L", peak: meter.left, rms: meter.rmsLeft, hold: meter.holdLeft),
            Channel(name: "R", peak: meter.right, rms: meter.rmsRight, hold: meter.holdRight),
        ]
        let isClipping = meter.isClipping
        ZStack {
            MeterWords()
            Canvas { context, size in
                draw(&context, size: size, channels: channels, isClipping: isClipping)
            }
        }
        .frame(height: 36)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityElement()
        .accessibilityLabel("Output level")
        .accessibilityValue(
            "Left \(Int(meter.left.rounded())) dB, right \(Int(meter.right.rounded())) dB peak" + (isClipping ? ", clipping" : ""))
        .accessibilityIdentifier("sound.output")
    }

    private struct Channel {
        let name: String
        let peak: Float
        let rms: Float
        let hold: Float
    }

    /// 0…1 along the bar. A gentle curve gives the loud end, where it matters, more room.
    static func position(_ decibels: Float) -> CGFloat {
        let linear = CGFloat((min(max(decibels, LevelMeter.floor), 0) - LevelMeter.floor) / -LevelMeter.floor)
        return pow(linear, 1.6)
    }

    private func draw(_ context: inout GraphicsContext, size: CGSize, channels: [Channel], isClipping: Bool) {
        for (row, channel) in channels.enumerated() {
            let track = Self.track(row, in: size)
            var bar = context
            bar.clip(to: Path(roundedRect: track, cornerRadius: 3))
            func fill(_ level: Float, _ opacity: Double) {
                bar.fill(
                    Path(CGRect(x: track.minX, y: track.minY, width: Self.position(level) * track.width, height: track.height)),
                    with: .color(.white.opacity(opacity)))
            }
            fill(0, 0.1)
            fill(channel.peak, 0.3)
            fill(channel.rms, 0.55)
            if channel.hold > LevelMeter.floor + 1 {
                bar.fill(
                    Path(CGRect(x: track.minX + Self.position(channel.hold) * track.width - 2, y: track.minY, width: 2, height: track.height)),
                    with: .color(.white))
            }
            if isClipping {
                bar.fill(
                    Path(CGRect(x: track.maxX - 14, y: track.minY, width: 14, height: track.height)), with: .color(BoomColor.destructive))
            }
        }
    }

    fileprivate static func track(_ row: Int, in size: CGSize) -> CGRect {
        CGRect(x: 16, y: 2 + CGFloat(row) * 10, width: max(size.width - 24, 1), height: 6)
    }
}

/// The meters' letters and scale: apart, since they never change while the bars do thirty times a second.
private struct MeterWords: View {
    private static let marks: [Float] = [-60, -30, -18, -12, -6, -3, 0]

    var body: some View {
        Canvas { context, size in
            for (row, name) in ["L", "R"].enumerated() {
                context.draw(
                    Text(name).font(.caption2.weight(.medium)).foregroundStyle(BoomColor.textSecondary),
                    at: CGPoint(x: 0, y: SoundOutputMeters.track(row, in: size).midY), anchor: .leading)
            }
            let track = SoundOutputMeters.track(0, in: size)
            for mark in Self.marks {
                context.draw(
                    Text(mark == 0 ? "0" : SoundText.whole(Double(mark))).font(.caption2.monospacedDigit())
                        .foregroundStyle(BoomColor.textSecondary),
                    at: CGPoint(x: track.minX + SoundOutputMeters.position(mark) * track.width, y: size.height - 6),
                    anchor: mark == LevelMeter.floor ? .leading : .center)
            }
        }
    }
}

/// What the amplifier really gives, measured over the last three seconds: after it against before it, so the preamp and
/// the bands are not part of the figure, and the words do not claim it.
struct LoudnessReading: View {
    let meter: LevelMeter

    var body: some View {
        Text(Self.words(gain: meter.loudness.map { Float($0.gain) }))
            .monospacedDigit()
            .accessibilityIdentifier("sound.loudness")
    }

    static func words(gain: Float?) -> String {
        guard let gain else { return "Loudness is measured while music plays" }
        let size = (abs(gain) * 10).rounded() / 10
        if size == 0 { return "The amplifier adds nothing" }
        // The sound is kept under full scale with the limiter's switch off, too, so the words do not name it.
        return String(format: gain > 0 ? "The amplifier adds %.1f dB" : "%.1f dB taken off to stay clean", size)
    }
}

/// How much the amplifier and the limiter hold back right now: turned down or rounded off.
struct LimiterReading: View {
    let meter: LevelMeter

    var body: some View {
        let reduction = meter.gainReduction
        HStack(spacing: 8) {
            // Whole decibels: a figure that changes thirty times a second cannot be read. The bar shows the rest.
            Text(reduction < 0.5 ? "Nothing held back" : "\(Int(reduction.rounded())) dB held back")
                .monospacedDigit()
            Spacer(minLength: 0)
            Capsule().fill(.white.opacity(0.1))
                .frame(width: 72, height: 6)
                .overlay(alignment: .trailing) {
                    Capsule().fill(.white.opacity(0.7)).frame(width: 72 * CGFloat(min(reduction / 12, 1)))
                }
                .clipShape(.capsule)
        }
        .accessibilityElement()
        .accessibilityLabel("Limiter")
        .accessibilityValue(reduction < 0.1 ? "Idle" : String(format: "Holding back %.1f dB", reduction))
        .accessibilityIdentifier("sound.limiterMeter")
    }
}
