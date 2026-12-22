#if os(macOS)
import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// The Mac's playback bar, as Apple Music's: a capsule of the system's clear glass over the bottom of the window's pages,
/// with the transport on the left, the song and its position in the middle, and the panel's buttons and the volume on the
/// right. It stays in place with nothing loaded and says so. Where it is narrow, the least important controls give way
/// (`MacBarFit`) and wait in the "more" menu, where the sleep timer always is.
///
/// Reads `AppServices` and `boomNavigator` from the environment. It draws its own glass: put it in the window as it
/// is, without a background of its own.
public struct MacPlayerBar: View {
    static let height: CGFloat = 56
    static let mostWidth: CGFloat = 760

    @Binding private var panel: NowPlayingPanel?
    private let onOpenNowPlaying: () -> Void

    @Environment(AppServices.self) private var services
    @State private var fit = MacBarFit(width: Self.mostWidth)

    /// - Parameters:
    ///   - panel: The window's side panel. The Lyrics and Up Next buttons open it on their tab, or close it when it
    ///     already shows that tab.
    ///   - onOpenNowPlaying: A click on the cover: show the full-window Now Playing.
    public init(panel: Binding<NowPlayingPanel?>, onOpenNowPlaying: @escaping () -> Void) {
        _panel = panel
        self.onOpenNowPlaying = onOpenNowPlaying
    }

    public var body: some View {
        let player = services.player
        HStack(spacing: 0) {
            transport(player, fit: fit)
            MacSongDisplay(player: player, showsPosition: fit.showsPosition, onOpen: onOpenNowPlaying)
                .padding(.horizontal, 8)
            trailing(player, fit: fit)
        }
        .padding(.leading, 8)
        .padding(.trailing, 9)
        .frame(maxWidth: Self.mostWidth)
        .frame(height: Self.height)
        .onGeometryChange(for: MacBarFit.self) { MacBarFit(width: $0.size.width) } action: { fit = $0 }
        .glassEffect(.regular, in: .capsule)
        .environment(\.colorScheme, .dark)
        .animation(.snappy(duration: 0.25), value: fit)
        .task(id: player.current?.artwork) { await CoverColors.shared.load(player.current?.artwork) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Player")
    }

    /// Each button is as wide as the way to its neighbours, so that the glyphs stand where Apple Music has them.
    private func transport(_ player: PlayerStore, fit: MacBarFit) -> some View {
        HStack(spacing: 0) {
            if fit.showsShuffleAndRepeat {
                MacBarButton(
                    systemName: "shuffle", label: player.isShuffled ? "Shuffle on" : "Shuffle off",
                    help: player.isShuffled ? "Turn shuffle off" : "Shuffle", size: 11, isOn: player.isShuffled,
                    isFaintWhenOff: true, diameter: 26
                ) { player.toggleShuffle() }
            }
            MacBarButton(systemName: "backward.fill", label: "Previous", size: 15, diameter: 28) { player.previous() }
                .disabled(player.current == nil)
            MacPlayButton(player: player, diameter: 38)
            MacBarButton(systemName: "forward.fill", label: "Next", size: 15, diameter: 26) { player.next() }
                .disabled(!player.hasNext)
            if fit.showsShuffleAndRepeat {
                MacBarButton(
                    systemName: player.repeatMode.glyph, label: player.repeatMode.label, help: player.repeatMode.label,
                    size: 11, isOn: player.repeatMode != .off, isFaintWhenOff: true, diameter: 30
                ) { player.cycleRepeatMode() }
            }
        }
        .fixedSize()
    }

    private func trailing(_ player: PlayerStore, fit: MacBarFit) -> some View {
        HStack(spacing: 4) {
            HStack(spacing: 0) {
                if fit.showsLike {
                    MacLikeButton(player: player, size: 15, diameter: 34)
                }
                MacMoreMenu(player: player, fit: fit, panel: $panel)
            }
            .padding(.trailing, 7)
            if fit.showsLyrics {
                MacBarButton(
                    systemName: "quote.bubble", label: "Lyrics", help: panel == .lyrics ? "Hide lyrics" : "Show lyrics",
                    size: 16, isOn: panel == .lyrics, diameter: 34
                ) { panel = panel == .lyrics ? nil : .lyrics }
            }
            MacBarButton(
                systemName: "list.bullet", label: "Up next", help: panel == .upNext ? "Hide Up Next" : "Show Up Next",
                size: 16, isOn: panel == .upNext, diameter: 34
            ) { panel = panel == .upNext ? nil : .upNext }
            if fit.showsEqualizer {
                MacEqualizerButton(isOn: services.equalizer.settings.isEnabled)
            }
            MacVolumeControl(player: player, showsSlider: false, glyphSize: 16, diameter: 34)
        }
        .fixedSize()
    }
}

/// Which of the bar's less important controls fit in its width. The equaliser goes first, then shuffle and repeat, like,
/// the position line, and last, beside a side panel that has its own switch to them, the lyrics.
struct MacBarFit: Equatable {
    var showsEqualizer: Bool
    var showsShuffleAndRepeat: Bool
    var showsLike: Bool
    var showsPosition: Bool
    var showsLyrics: Bool

    init(width: CGFloat) {
        showsEqualizer = width >= 640
        showsShuffleAndRepeat = width >= 600
        showsLike = width >= 480
        showsPosition = width >= 420
        showsLyrics = width >= 340
    }
}

private struct MacEqualizerButton: View {
    let isOn: Bool
    @Environment(\.boomNavigator) private var navigator

    var body: some View {
        MacBarButton(
            systemName: "slider.vertical.3", label: isOn ? "Sound, equaliser on" : "Sound, equaliser off",
            help: isOn ? "Equaliser (on)" : "Equaliser (off)", size: 16, isOn: isOn, diameter: 34
        ) { navigator.openEqualizer() }
    }
}

/// The middle of the bar, like the Music app's display: the cover (a click opens Now Playing), the title, the artist
/// and album, and under them the song's position.
struct MacSongDisplay: View {
    let player: PlayerStore
    var showsPosition = true
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            MacCoverButton(song: player.current, onOpen: onOpen, side: 34)
            if let song = player.current {
                VStack(alignment: .leading, spacing: 0) {
                    // Cut short with the whole title in its tooltip, not scrolled: a scrolling title costs
                    // the always-visible bar several percent of a core for as long as it shows.
                    Text(song.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(BoomColor.textPrimary)
                        .lineLimit(1)
                        .help(song.title)
                    subtitle(song)
                    if showsPosition {
                        Scrubber(player: player, isInline: true)
                            .frame(height: 13)
                            .help("Drag to move through the song")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text("Not Playing")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(BoomColor.textTertiary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("Nothing is playing")
            }
        }
    }

    @ViewBuilder
    private func subtitle(_ song: Song) -> some View {
        if let failure = player.status.failureMessage {
            Label(failure, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(BoomColor.accent)
                .lineLimit(1)
                .help(failure)
        } else {
            HStack(spacing: 4) {
                SongMarks(song.videoId, size: 10)
                Text([song.artistLine, song.album?.name].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — "))
                    .font(.system(size: 12))
                    .foregroundStyle(BoomColor.textPrimary)
                    .lineLimit(1)
            }
        }
    }
}

/// The cover in the bar. Under the pointer it shows that a click opens Now Playing.
struct MacCoverButton: View {
    let song: Song?
    let onOpen: () -> Void
    let side: CGFloat

    @State private var isHovering = false

    var body: some View {
        Button(action: onOpen) {
            ZStack {
                if let song {
                    ArtworkView(song.artwork, width: side, cornerRadius: 6)
                } else {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                        .overlay {
                            Image(systemName: "music.note")
                                .font(.system(size: side * 0.4))
                                .foregroundStyle(BoomColor.textTertiary)
                        }
                }
                if isHovering && song != nil {
                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.black.opacity(0.45))
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: side, height: side)
            .contentShape(.rect(cornerRadius: 6))
        }
        .buttonStyle(PressScaleStyle(scale: 0.94))
        .disabled(song == nil)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .accessibilityLabel(song.map { "Now Playing: \($0.title), \($0.artistLine)" } ?? "Nothing is playing")
        .accessibilityHint("Opens Now Playing")
        .help("Show Now Playing")
    }
}

/// Thumbs up for the playing song. Signed out, it asks to sign in first: a rating needs an account.
struct MacLikeButton: View {
    let player: PlayerStore
    let size: CGFloat
    let diameter: CGFloat

    @Environment(AppServices.self) private var services
    @Environment(\.boomNavigator) private var navigator

    var body: some View {
        let isOn = player.likeStatus == .like
        Button {
            guard services.session.isSignedIn else { return navigator.signIn() }
            player.setLike(isOn ? .indifferent : .like)
        } label: {
            MacGlyph(systemName: isOn ? "hand.thumbsup.fill" : "hand.thumbsup", size: size, isOn: isOn)
        }
        .buttonStyle(MacGlyphButtonStyle(diameter: diameter))
        .disabled(player.current == nil)
        .accessibilityLabel("Like")
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .help(isOn ? "Remove like" : "Like")
    }
}
#endif
