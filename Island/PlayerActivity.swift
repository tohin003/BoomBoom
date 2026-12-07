import ActivityKit
import AppIntents
import BoomIsland
import SwiftUI
import WidgetKit

/// The widget extension: BoomBoom's Live Activity and nothing else.
@main
struct IslandBundle: WidgetBundle {
    var body: some Widget {
        PlayerActivity()
    }
}

/// Brings the library's button intent into this extension's App Intents metadata.
struct IslandIntents: AppIntentsPackage {
    static var includedPackages: [any AppIntentsPackage.Type] { [BoomIslandIntents.self] }
}

/// `BoomColor.accent` from BoomDesign; the extension links none of the app's screen packages.
private let accent = Color(red: 1, green: 0xD6 / 255.0, blue: 0x0A / 255.0)
private let secondary = Color.white.opacity(0.6)

/// The song playing: compact and minimal in the island, the player's controls when it opens, and the Lock Screen.
struct PlayerActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: BoomIslandAttributes.self) { context in
            LockScreen(state: shown(context))
                .activityBackgroundTint(Color.black.opacity(0.85))
                .activitySystemActionForegroundColor(accent)
        } dynamicIsland: { context in
            let state = shown(context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    PlayingMark(state: state).font(.title3).padding(.top, 6)
                }
                DynamicIslandExpandedRegion(.center) {
                    Titles(state: state)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    LikeButton(state: state).font(.title3).padding(.top, 6)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 4) {
                        ProgressRow(state: state)
                        HStack(spacing: 40) { TransportButtons(state: state) }.font(.title3)
                        SettingsRow(state: state)
                    }
                    .padding(.horizontal, 8)
                }
            } compactLeading: {
                PlayingMark(state: state)
            } compactTrailing: {
                WidthAware { limited in
                    if limited { PlayingMark(state: state) } else { Elapsed(state: state).frame(maxWidth: mayPassAnHour(state) ? 58 : 44) }
                }
            } minimal: {
                WidthAware { limited in
                    PlayingMark(state: state).font(limited ? .caption2 : .caption)
                }
            }
            .keylineTint(accent)
        }
    }
}

/// A stale island has not heard from the app since the song should have moved on: it stops claiming anything.
private func shown(_ context: ActivityViewContext<BoomIslandAttributes>) -> IslandState {
    context.isStale ? context.state.stale(at: .now) : context.state
}

/// A running clock's ideal width is unbounded, so it gets a fixed one: wider when it may show hours.
private func mayPassAnHour(_ state: IslandState) -> Bool {
    (state.duration ?? .infinity) >= 3600
}

// MARK: Layouts

private struct LockScreen: View {
    let state: IslandState

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                PlayingMark(state: state).font(.title3)
                Titles(state: state)
                LikeButton(state: state).font(.title3)
            }
            ProgressRow(state: state)
            HStack(spacing: 0) {
                ShuffleButton(state: state)
                Spacer(minLength: 8)
                RepeatButton(state: state)
                Spacer(minLength: 8)
                TransportButtons(state: state).font(.title2).padding(.horizontal, 10)
                Spacer(minLength: 8)
                EqualizerButton(state: state)
                Spacer(minLength: 8)
                PresetButton(state: state)
            }
            .font(.body)
            if state.sleep != nil { SleepLabel(state: state).frame(maxWidth: .infinity, alignment: .leading) }
        }
        .padding(14)
        .foregroundStyle(.white)
    }
}

private struct Titles: View {
    let state: IslandState

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(state.title).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
            Text(state.artist).font(.caption).foregroundStyle(secondary)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct ProgressRow: View {
    let state: IslandState

    var body: some View {
        HStack(spacing: 8) {
            Elapsed(state: state).frame(width: mayPassAnHour(state) ? 52 : 40, alignment: .leading)
            if let span = state.runningSpan {
                ProgressView(timerInterval: span, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
            } else {
                ProgressView(value: state.fraction(at: .now))
            }
            Remaining(state: state).frame(width: mayPassAnHour(state) ? 58 : 44, alignment: .trailing)
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(secondary)
        .tint(accent)
    }
}

/// The settings row of the open island: shuffle, repeat, the equaliser and its preset, and the sleep timer when set.
private struct SettingsRow: View {
    let state: IslandState

    var body: some View {
        HStack(spacing: 18) {
            ShuffleButton(state: state)
            RepeatButton(state: state)
            EqualizerButton(state: state)
            PresetButton(state: state)
            Spacer(minLength: 0)
            if state.sleep != nil { SleepLabel(state: state) }
        }
        .font(.subheadline)
    }
}

// MARK: Pieces

/// A small mark for playing or paused: always a waveform, lit while playing and dimmed while not. Never a pause
/// glyph, which on iOS means "playing, tap to pause".
private struct PlayingMark: View {
    let state: IslandState

    var body: some View {
        Image(systemName: "waveform")
            .foregroundStyle(state.isPlaying ? accent : Color.white.opacity(0.35))
            .accessibilityLabel(state.isPlaying ? "Playing" : "Paused")
    }
}

/// Time into the song, running by itself while it plays.
private struct Elapsed: View {
    let state: IslandState

    var body: some View {
        if case .running(let since) = state.position {
            // A song of unknown length still gets an end, a day away: the clock only needs a span to run in.
            Text(timerInterval: since...since.addingTimeInterval(state.duration ?? 86_400), countsDown: false)
                .monospacedDigit()
                .foregroundStyle(accent)
        } else {
            Text(clock(state.elapsed(at: .now))).monospacedDigit().foregroundStyle(accent)
        }
    }
}

/// Time left in the song with a minus sign, as iOS shows it, counting down by itself while it plays; empty while the
/// length is unknown.
private struct Remaining: View {
    let state: IslandState

    var body: some View {
        if let span = state.runningSpan {
            Text("-\(Text(timerInterval: span, countsDown: true))").monospacedDigit().multilineTextAlignment(.trailing)
        } else if let duration = state.duration {
            Text("-" + clock(max(0, duration - state.elapsed(at: .now))))
        }
    }
}

private struct TransportButtons: View {
    let state: IslandState

    var body: some View {
        // Never disabled: on the first song, or past a song's first seconds, the player starts the song again.
        Button(intent: IslandIntent(.previous)) { Image(systemName: "backward.fill") }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .accessibilityLabel("Previous song")
        // Sends what it shows, so a stale island can never turn a play into a pause.
        Button(intent: IslandIntent(state.isPlaying ? .pause : .play)) {
            Image(systemName: state.isPlaying ? "pause.fill" : "play.fill").frame(width: 30)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .accessibilityLabel(state.isPlaying ? "Pause" : "Play")
        .accessibilityValue(state.isPlaying ? "Playing" : "Paused")
        Button(intent: IslandIntent(.next)) { Image(systemName: "forward.fill") }
            .disabledLook(!state.hasNext)
            .accessibilityLabel("Next song")
    }
}

private struct LikeButton: View {
    let state: IslandState

    var body: some View {
        Button(intent: IslandIntent(.like)) {
            Image(systemName: state.isLiked ? "heart.fill" : "heart")
                .foregroundStyle(state.isLiked ? accent : .white)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state.isLiked ? "Remove like" : "Like")
        .accessibilityValue(state.isLiked ? "Liked" : "Not liked")
    }
}

private struct ShuffleButton: View {
    let state: IslandState

    var body: some View {
        Button(intent: IslandIntent(.shuffle)) {
            Image(systemName: "shuffle").foregroundStyle(state.isShuffled ? accent : secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state.isShuffled ? "Turn shuffle off" : "Turn shuffle on")
        .accessibilityValue(state.isShuffled ? "Shuffle on" : "Shuffle off")
    }
}

private struct RepeatButton: View {
    let state: IslandState

    var body: some View {
        Button(intent: IslandIntent(.repeatMode)) {
            Image(systemName: state.repeatMode == .one ? "repeat.1" : "repeat")
                .foregroundStyle(state.repeatMode == .off ? secondary : accent)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(action)
        .accessibilityValue(shown)
    }

    private var action: String {
        switch state.repeatMode {
        case .off: "Repeat all"
        case .all: "Repeat one"
        case .one: "Turn repeat off"
        }
    }

    private var shown: String {
        switch state.repeatMode {
        case .off: "Repeat off"
        case .all: "Repeating all"
        case .one: "Repeating one song"
        }
    }
}

private struct EqualizerButton: View {
    let state: IslandState

    var body: some View {
        Button(intent: IslandIntent(.equalizer)) {
            Image(systemName: "slider.vertical.3").foregroundStyle(state.isEqualizerOn ? accent : secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state.isEqualizerOn ? "Turn equaliser off" : "Turn equaliser on")
        .accessibilityValue(state.isEqualizerOn ? "Equaliser on" : "Equaliser off")
    }
}

/// The selected preset's name; a tap moves to the next favourite preset. A sound tuned by hand shows "Custom" as
/// plain text, not a button: moving on from it would overwrite it with no way back.
private struct PresetButton: View {
    let state: IslandState

    var body: some View {
        if let name = state.presetName {
            Button(intent: IslandIntent(.nextPreset)) {
                Text(name)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .foregroundStyle(state.isEqualizerOn ? accent : secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Switch to the next preset")
            .accessibilityValue("Preset \(name)")
        } else {
            Text("Custom")
                .font(.caption)
                .lineLimit(1)
                .foregroundStyle(secondary)
                .accessibilityLabel("Equaliser preset")
                .accessibilityValue("Custom sound")
        }
    }
}

private struct SleepLabel: View {
    let state: IslandState

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "moon.zzz.fill")
            switch state.sleep {
            // A running clock's ideal width is unbounded, so it gets a fixed one; never `fixedSize()` it.
            case .at(let date): Text(timerInterval: min(date, .now)...date, countsDown: true).monospacedDigit().frame(width: 40)
            case .endOfSong: Text("End of song").lineLimit(1)
            case nil: EmptyView()
            }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(accent)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sleep timer")
        .accessibilityValue(left)
    }

    private var left: Text {
        switch state.sleep {
        case .at(let date): Text("\(Text(date, style: .relative)) left")
        case .endOfSong: Text("Pauses at the end of the song")
        case nil: Text("")
        }
    }
}

/// iOS 27 can make the island narrow; earlier systems never do.
private struct WidthAware<Content: View>: View {
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        if #available(iOS 27, *) { Reader(content: content) } else { content(false) }
    }

    @available(iOS 27, *)
    private struct Reader: View {
        @Environment(\.isDynamicIslandLimitedInWidth) private var limited
        let content: (Bool) -> Content

        var body: some View { content(limited) }
    }
}

private extension View {
    /// Shown dimmed, and does nothing, when there is nothing to go to.
    func disabledLook(_ isDisabled: Bool) -> some View {
        buttonStyle(.plain).foregroundStyle(isDisabled ? Color.white.opacity(0.3) : .white).disabled(isDisabled)
    }
}

private func clock(_ seconds: TimeInterval) -> String {
    Duration.seconds(max(0, seconds)).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
}
