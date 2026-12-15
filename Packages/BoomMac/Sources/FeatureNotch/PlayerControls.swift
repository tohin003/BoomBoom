import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

// The player's controls, shared by the island and the menu bar player. Each takes its look (button style, tint)
// from where it is placed.

/// Previous, play or pause, next.
struct TransportControls: View {
    let player: PlayerStore
    var glyph: CGFloat = 17
    var spacing: CGFloat = 18
    /// The play button's own style, so it can stand out where the others do not.
    var prominentPlay = false

    var body: some View {
        let hasSong = player.current != nil
        HStack(spacing: spacing) {
            Button { player.previous() } label: {
                Image(systemName: "backward.fill").font(.system(size: glyph * 0.82))
            }
            .disabled(!hasSong)
            .accessibilityLabel("Previous")

            playButton.disabled(!hasSong)

            Button { player.next() } label: {
                Image(systemName: "forward.fill").font(.system(size: glyph * 0.82))
            }
            .disabled(!player.hasNext)
            .accessibilityLabel("Next")
        }
    }

    @ViewBuilder private var playButton: some View {
        let playing = player.isPlayingOrAboutTo
        let button = Button { player.togglePlayPause() } label: {
            Image(systemName: playing ? "pause.fill" : "play.fill")
                .font(.system(size: glyph))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: glyph * 1.3, height: glyph * 1.3)
        }
        .accessibilityLabel(playing ? "Pause" : "Play")
        if prominentPlay {
            button.buttonStyle(.glassProminent).tint(BoomColor.accent).foregroundStyle(BoomColor.onAccent)
        } else {
            button
        }
    }
}

/// Thumbs up, as everywhere else in the app: liked songs show it filled, in the accent.
struct LikeButton: View {
    let player: PlayerStore
    var glyph: CGFloat = 15

    var body: some View {
        let liked = player.likeStatus == .like
        Button { player.setLike(liked ? .indifferent : .like) } label: {
            Image(systemName: liked ? "hand.thumbsup.fill" : "hand.thumbsup")
                .font(.system(size: glyph))
                .foregroundStyle(liked ? AnyShapeStyle(BoomColor.accent) : AnyShapeStyle(.primary))
                .contentTransition(.symbolEffect(.replace))
        }
        .disabled(player.current == nil)
        .accessibilityLabel("Like")
        .accessibilityValue(liked ? "Liked" : "Not liked")
        .accessibilityAddTraits(liked ? .isSelected : [])
    }
}

/// The position in the song, with the time played and the song's length. Seeks when let go.
struct ScrubberRow: View {
    let player: PlayerStore
    /// Nil while the thumb follows the clock.
    @State private var hold: ScrubHold?
    @Environment(\.isOnScreen) private var isOnScreen
    /// The clock's last reading while the window cannot be seen, nil while it can. A closed menu bar panel keeps its
    /// window and this view: frozen, it stops redrawing with the clock.
    @State private var frozen: (position: Double, duration: Double)?

    var body: some View {
        let clock = frozen ?? (player.clock.position, player.clock.duration)
        let duration = max(clock.duration, 0)
        let playing = player.currentEntryID
        let position = min(hold?.shown(playing: playing) ?? clock.position, max(duration, 0))
        HStack(spacing: 8) {
            Text(boomTime(position))
                .frame(minWidth: 34, alignment: .trailing)
            Slider(
                value: Binding(
                    get: { position },
                    set: { value in
                        if hold != nil {
                            hold?.drag(to: value, playing: player.currentEntryID)
                        } else {
                            player.seek(to: value)
                        }
                    }),
                in: 0...max(duration, 1)
            ) { editing in
                if editing {
                    hold = ScrubHold(entry: player.currentEntryID)
                } else {
                    if let target = hold?.target(playing: player.currentEntryID) { player.seek(to: target) }
                    hold = nil
                }
            }
            .controlSize(.mini)
            .disabled(duration <= 0)
            .accessibilityLabel("Position")
            .accessibilityValue("\(boomTime(position)) of \(boomTime(duration))")
            Text(boomTime(duration))
                .frame(minWidth: 34, alignment: .leading)
        }
        .font(BoomFont.time)
        .foregroundStyle(.secondary)
        .onChange(of: isOnScreen, initial: true) { _, seen in
            frozen = seen ? nil : (player.clock.position, player.clock.duration)
        }
    }
}

/// The thumb held down: where it was dragged, and the queue entry it was picked up on. Changed only by `drag`.
struct ScrubHold: Equatable {
    let entry: UUID?
    private(set) var value: Double?

    init(entry: UUID?) {
        self.entry = entry
    }

    /// A drag picked up on an earlier song stays dead until let go.
    mutating func drag(to value: Double, playing: UUID?) {
        guard playing == entry else { return }
        self.value = value
    }

    /// Where the thumb shows while held; nil to follow the clock.
    func shown(playing: UUID?) -> Double? { playing == entry ? value : nil }

    /// Where to seek when let go: nowhere once another song plays.
    func target(playing: UUID?) -> Double? { shown(playing: playing) }
}

/// The player's own volume, on top of the Mac's.
struct VolumeControl: View {
    let player: PlayerStore
    var width: CGFloat? = nil

    var body: some View {
        let volume = Double(player.volume)
        HStack(spacing: 6) {
            Image(systemName: volume <= 0 ? "speaker.slash.fill" : "speaker.fill")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .frame(width: 14)
                .accessibilityHidden(true)
            Slider(value: Binding(get: { volume }, set: { player.volume = Float($0) }), in: 0...1)
                .controlSize(.mini)
                .frame(width: width)
                .accessibilityLabel("Volume")
                .accessibilityValue("\(Int((volume * 100).rounded())) percent")
            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }
}

extension Color {
    init(_ swatch: CoverPalette.Swatch) {
        self.init(.sRGB, red: swatch.red, green: swatch.green, blue: swatch.blue)
    }
}
