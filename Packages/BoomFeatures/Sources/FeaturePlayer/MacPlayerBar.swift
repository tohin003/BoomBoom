#if os(macOS)
import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// The Mac's playback bar: a strip of the system's glass meant to float over the bottom of the window's pages, with
/// the transport on the left, the song and its position in the middle, and the volume and the side panel's buttons
/// on the right. It stays in place with nothing loaded and says so. Narrower than about 960 pt, the least important
/// controls give way first: the sleep timer, then the equaliser, then the volume slider (the speaker then opens one),
/// then shuffle and repeat.
///
/// Reads `AppServices` and `boomNavigator` from the environment. It draws its own glass: put it in the window as it
/// is, without a background of its own.
public struct MacPlayerBar: View {
    /// The bar's height, for the room the pages keep clear under it.
    public static let height: CGFloat = 64

    @Binding private var panel: NowPlayingPanel?
    private let onOpenNowPlaying: () -> Void

    @Environment(AppServices.self) private var services
    @State private var width: CGFloat = 1000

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
        let fit = MacBarFit(width: width)
        HStack(spacing: 0) {
            transport(player, fit: fit)
            Spacer(minLength: 10)
            MacSongDisplay(player: player, onOpen: onOpenNowPlaying)
                .frame(maxWidth: 600)
                .layoutPriority(1)
            Spacer(minLength: 10)
            trailing(player, fit: fit)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        .glassEffect(.regular, in: ConcentricRectangle(corners: .concentric(minimum: .fixed(16)), isUniform: true))
        .environment(\.colorScheme, .dark)
        .animation(.snappy(duration: 0.25), value: fit)
        .task(id: player.current?.artwork) { await CoverColors.shared.load(player.current?.artwork) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Player")
    }

    private func transport(_ player: PlayerStore, fit: MacBarFit) -> some View {
        HStack(spacing: 2) {
            if fit.showsShuffleAndRepeat {
                MacBarButton(
                    systemName: "shuffle", label: player.isShuffled ? "Shuffle on" : "Shuffle off",
                    help: player.isShuffled ? "Turn shuffle off" : "Shuffle", size: 13, isOn: player.isShuffled
                ) { player.toggleShuffle() }
            }
            MacBarButton(systemName: "backward.fill", label: "Previous", size: 15) { player.previous() }
                .disabled(player.current == nil)
            MacPlayButton(player: player)
            MacBarButton(systemName: "forward.fill", label: "Next", size: 15) { player.next() }
                .disabled(!player.hasNext)
            if fit.showsShuffleAndRepeat {
                MacBarButton(
                    systemName: player.repeatMode.glyph, label: player.repeatMode.label, help: player.repeatMode.label,
                    size: 13, isOn: player.repeatMode != .off
                ) { player.cycleRepeatMode() }
            }
        }
        .fixedSize()
    }

    private func trailing(_ player: PlayerStore, fit: MacBarFit) -> some View {
        let eqOn = services.equalizer.settings.isEnabled
        return HStack(spacing: 2) {
            MacVolumeControl(player: player, showsSlider: fit.showsVolumeSlider)
                .padding(.trailing, 6)
            MacBarButton(
                systemName: "quote.bubble", label: "Lyrics", help: panel == .lyrics ? "Hide lyrics" : "Show lyrics",
                isOn: panel == .lyrics
            ) { panel = panel == .lyrics ? nil : .lyrics }
            MacBarButton(
                systemName: "list.bullet", label: "Up next", help: panel == .upNext ? "Hide Up Next" : "Show Up Next",
                isOn: panel == .upNext
            ) { panel = panel == .upNext ? nil : .upNext }
            if fit.showsEqualizer {
                MacEqualizerButton(isOn: eqOn)
            }
            if fit.showsSleepTimer {
                MacSleepTimerMenu(player: player)
            }
        }
        .fixedSize()
    }
}

/// Which of the bar's less important controls fit in its width.
struct MacBarFit: Equatable {
    var showsShuffleAndRepeat: Bool
    var showsVolumeSlider: Bool
    var showsEqualizer: Bool
    var showsSleepTimer: Bool

    init(width: CGFloat) {
        showsShuffleAndRepeat = width >= 700
        showsVolumeSlider = width >= 800
        showsEqualizer = width >= 880
        showsSleepTimer = width >= 960
    }
}

private struct MacEqualizerButton: View {
    let isOn: Bool
    @Environment(\.boomNavigator) private var navigator

    var body: some View {
        MacBarButton(
            systemName: "slider.vertical.3", label: isOn ? "Sound, equaliser on" : "Sound, equaliser off",
            help: isOn ? "Equaliser (on)" : "Equaliser (off)", isOn: isOn
        ) { navigator.openEqualizer() }
    }
}

/// The middle of the bar, like the Music app's display: the cover (a click opens Now Playing), the title, the artist
/// and album, like and more, and the song's position.
struct MacSongDisplay: View {
    let player: PlayerStore
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            MacCoverButton(song: player.current, onOpen: onOpen)
            if let song = player.current {
                VStack(spacing: 1) {
                    HStack(spacing: 4) {
                        VStack(alignment: .leading, spacing: 1) {
                            // Cut short with the whole title in its tooltip, not scrolled: a scrolling title costs
                            // the always-visible bar several percent of a core for as long as it shows.
                            Text(song.title)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(BoomColor.textPrimary)
                                .lineLimit(1)
                                .help(song.title)
                            subtitle(song)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        MacLikeButton(player: player)
                        MacMoreMenu()
                    }
                    Scrubber(player: player, isInline: true)
                        .help("Drag to move through the song")
                }
            } else {
                Text("Not Playing")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(BoomColor.textTertiary)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("Nothing is playing")
            }
        }
        .frame(minWidth: 220)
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
                    .font(.system(size: 11))
                    .foregroundStyle(BoomColor.textSecondary)
                    .lineLimit(1)
            }
        }
    }
}

/// The cover in the bar. Under the pointer it shows that a click opens Now Playing.
struct MacCoverButton: View {
    let song: Song?
    let onOpen: () -> Void
    var side: CGFloat = 44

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
    var size: CGFloat = 13
    var diameter: CGFloat = 26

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
