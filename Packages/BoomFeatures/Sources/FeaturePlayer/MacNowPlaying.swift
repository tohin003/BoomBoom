#if os(macOS)
import AppKit
import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// The Mac's full-window Now Playing: the cover's own colours drifting slowly behind a large cover, the title, the
/// position and the controls, with the lyrics, Up Next or the related music beside them. Escape or the close button
/// closes it.
///
/// Lay it over the whole window. While `isPresented` is false it draws nothing, runs nothing and lets every click
/// through. Reads `AppServices` and `boomNavigator` from the environment.
public struct MacNowPlaying: View {
    @Binding private var isPresented: Bool
    private let onCovered: () -> Void
    /// `isPresented`, a moment later: changed with the slide's animation, whose end says that it covers the window.
    @State private var isShown = false

    /// - Parameters:
    ///   - isPresented: Shows it; set back to false when it closes.
    ///   - onCovered: Called once it has slid up and covers the whole window: what is behind need not be drawn.
    public init(isPresented: Binding<Bool>, onCovered: @escaping () -> Void) {
        _isPresented = isPresented
        self.onCovered = onCovered
    }

    public var body: some View {
        ZStack {
            if isShown {
                MacNowPlayingStage(close: { isPresented = false })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onChange(of: isPresented, initial: true) { _, isPresented in
            // Until the spring is still: it counts as complete a point short of the top.
            withAnimation(.spring(duration: 0.45, bounce: 0.05), completionCriteria: .removed) {
                isShown = isPresented
            } completion: {
                if isPresented { onCovered() }
            }
        }
    }
}

private struct MacNowPlayingStage: View {
    let close: () -> Void

    @Environment(AppServices.self) private var services
    @Environment(\.isOnScreen) private var isOnScreen
    @State private var coverBox = CGSize(width: 400, height: 400)
    @FocusState private var hasKeyboard: Bool

    var body: some View {
        let player = services.player
        let song = player.current
        ZStack {
            CoverBackdrop()
                .risesFromNotchStrip()

            VStack(spacing: 0) {
                topBar(player)
                NowPlayingColumns(hasSide: song != nil) { column in
                    playerColumn(player, song: song, column: column)
                } side: {
                    MacNowPlayingSide(player: player)
                }
            }
        }
        .contentShape(Rectangle())
        // Takes the keyboard from whatever had it behind (the search field, the sidebar's list), which would go on
        // answering keys and drawing its focus ring.
        .focusable()
        .focusEffectDisabled()
        .focused($hasKeyboard)
        .onAppear { hasKeyboard = true }
        .task(id: song?.artwork) { await CoverColors.shared.load(song?.artwork) }
        .onChange(of: song == nil) { _, isEmpty in if isEmpty { close() } }
        .environment(macPlayerExtras)
        .environment(\.colorScheme, .dark)
        .tint(BoomColor.accent)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Now Playing")
    }

    /// Where the song plays from, in the middle (clear of the window's own buttons at the top left), and on the
    /// right the close button.
    private func topBar(_ player: PlayerStore) -> some View {
        ZStack {
            Text(player.playingFrom)
                .font(.subheadline)
                .foregroundStyle(BoomColor.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 120)
            Button(action: close) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(BoomColor.textPrimary)
                    .frame(width: 36, height: 36)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Close Now Playing")
            .help("Close Now Playing (Esc)")
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    /// The cover takes the height the controls under it leave, up to the column's width. When the track has a video,
    /// a Song / Video switch sits above it; on Video the picture plays where the cover is, as wide as the cover's
    /// box (which keeps its size, so the switch stays where it was).
    private func playerColumn(_ player: PlayerStore, song: Song?, column: CGFloat) -> some View {
        let video = services.video
        let source = video?.source
        let state = video?.state ?? .song
        let showsPicture = source != nil && state.mode == .video
        let isWide = song?.kind == .video
        return VStack(spacing: 0) {
            if let video, source != nil {
                MacVideoSwitch(store: video)
                    .padding(.bottom, 14)
            }
            Color.clear
                .frame(maxWidth: .infinity, minHeight: 80, maxHeight: isWide ? column * 9 / 16 : column)
                .onGeometryChange(for: CGSize.self, of: \.size) { coverBox = $0 }
                .overlay {
                    let wide = max(min(coverBox.width, coverBox.height * 16 / 9), 80)
                    let width = isWide ? wide : max(min(coverBox.width, coverBox.height), 80)
                    let isShowing = if case .video(.showing) = state { true } else { false }
                    ZStack {
                        cover(song, side: width)
                            .opacity(isShowing ? 0 : 1)
                        if let video, showsPicture {
                            MacVideoPicture(store: video, state: state, isOnScreen: isOnScreen)
                                .frame(width: wide, height: wide * 9 / 16)
                                .background {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(.black)
                                        .shadow(color: .black.opacity(0.45), radius: 30, y: 18)
                                }
                                .opacity(isShowing ? 1 : 0)
                                .accessibilityLabel("Video")
                        }
                    }
                    .animation(.easeInOut(duration: 0.25), value: isShowing)
                }
            TitleBlock()
                .padding(.top, 22)
            PositionRow()
                .padding(.top, 14)
            TransportRow()
                .padding(.top, 8)
            HStack(spacing: 4) {
                MacVolumeControl(player: player, sliderWidth: 150)
                Spacer()
                MacBarButton(
                    systemName: "slider.vertical.3", label: "Equaliser", isOn: services.equalizer.settings.isEnabled
                ) { navigator.openEqualizer() }
                MacSleepTimerMenu(player: player)
            }
            .padding(.top, 14)
        }
    }

    private func cover(_ song: Song?, side: CGFloat) -> some View {
        Group {
            if let song, song.kind == .video {
                // A video's picture is wide: shown whole at the column's width, with no bars above and below.
                ArtworkView(song.artwork, width: side, height: side * 9 / 16, cornerRadius: 12)
            } else {
                ArtworkView(song?.artwork ?? .empty, width: side, cornerRadius: 12)
            }
        }
        .shadow(color: .black.opacity(0.45), radius: 30, y: 18)
        .accessibilityHidden(true)
    }

    @Environment(\.boomNavigator) private var navigator
}

/// The player's column and, in a window wide enough, the side beside it. Both widths come from the space offered,
/// never from what the two draw: a side can come out a fraction of a point wider than its room (some plain lyrics in
/// a scroll view come out half a point wider), and a column that followed the drawn width would change that side's
/// room again on every pass, without end.
struct NowPlayingColumns<Column: View, Side: View>: View {
    let hasSide: Bool
    @ViewBuilder let column: (CGFloat) -> Column
    @ViewBuilder let side: () -> Side

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let showsSide = hasSide && width >= 900
            // In a low window the column is as narrow as its cover, so the title and controls line up with it. 250 is
            // what they take under the cover, with the margin below.
            let tallest = max(proxy.size.height - 250, 290)
            let column = min(showsSide ? max(width * 0.36, 320) : width - 96, 460, tallest)
            HStack(spacing: 64) {
                self.column(column)
                    .frame(width: column)
                if showsSide {
                    side()
                        .frame(maxWidth: 520, maxHeight: .infinity)
                }
            }
            .padding(.horizontal, 48)
            .padding(.bottom, 28)
            .frame(width: width, height: proxy.size.height)
        }
    }
}

/// Beside the cover: the lyrics (large), Up Next or the related music, with the switch between them above.
struct MacNowPlayingSide: View {
    let player: PlayerStore

    @Environment(PlayerExtras.self) private var extras
    /// The side the listener picked, kept between launches; nil until they pick one.
    @AppStorage("nowPlayingSide") private var picked: NowPlayingPanel?
    /// The side last shown without a pick.
    @State private var last = NowPlayingPanel.lyrics

    var body: some View {
        let song = player.current?.videoId
        let unpicked = Self.unpicked(lyrics: extras.lyrics(for: song), last: last)
        let side = picked ?? unpicked
        VStack(spacing: 14) {
            Picker("Show", selection: Binding(get: { side }, set: { picked = $0 })) {
                ForEach(NowPlayingPanel.allCases, id: \.self) { item in
                    Text(item.name).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Lyrics, Up Next or Related")

            Group {
                switch side {
                case .lyrics: LyricsPanel(isLarge: true)
                case .upNext: UpNextView()
                case .related: RelatedPanel()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .mask(fade(top: side == .lyrics ? 0.1 : 0.02))
        }
        .animation(.easeInOut(duration: 0.3), value: side)
        .onChange(of: unpicked) { last = unpicked }
        .task(id: song) {
            if picked == nil { await extras.loadLyrics(player) }
        }
    }

    /// The side shown while the listener has picked none: the lyrics when the song has some, Up Next otherwise. Until
    /// the answer is here, the side stays as it was for the song before.
    static func unpicked(lyrics: PlayerExtras.Shown<Lyrics?>, last: NowPlayingPanel) -> NowPlayingPanel {
        switch lyrics {
        case .loading: last
        case .loaded(let lyrics?) where !lyrics.lines.isEmpty: .lyrics
        case .loaded, .failed: .upNext
        }
    }

    /// The side fades out at the top and bottom edges instead of being cut.
    private func fade(top: CGFloat) -> some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0), .init(color: .black, location: top),
                .init(color: .black, location: 0.85), .init(color: .clear, location: 1),
            ], startPoint: .top, endPoint: .bottom)
    }
}
#endif
