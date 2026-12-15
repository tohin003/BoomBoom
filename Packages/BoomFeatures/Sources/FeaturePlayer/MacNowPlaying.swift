#if os(macOS)
import AppKit
import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// The Mac's full-window Now Playing: the cover's own colours drifting slowly behind a large cover, the title, the
/// position and the controls, with the lyrics beside them when the song has some (Up Next otherwise). Escape or the
/// close button closes it.
///
/// Lay it over the whole window. While `isPresented` is false it draws nothing, runs nothing and lets every click
/// through. Reads `AppServices` and `boomNavigator` from the environment.
public struct MacNowPlaying: View {
    @Binding private var isPresented: Bool

    /// - Parameter isPresented: Shows it; set back to false when it closes.
    public init(isPresented: Binding<Bool>) {
        _isPresented = isPresented
    }

    public var body: some View {
        ZStack {
            if isPresented {
                MacNowPlayingStage(close: { isPresented = false })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.45, bounce: 0.05), value: isPresented)
    }
}

private struct MacNowPlayingStage: View {
    let close: () -> Void

    @Environment(AppServices.self) private var services
    @Environment(\.isOnScreen) private var isOnScreen
    @State private var palette = CoverPalette.fallback
    @State private var coverBox = CGSize(width: 400, height: 400)

    var body: some View {
        let player = services.player
        let song = player.current
        ZStack {
            ZStack {
                CoverBackdrop(palette: palette)
                    .id(palette)
                    .transition(.opacity)
            }
            .animation(.easeInOut(duration: 1.2), value: palette)
            .ignoresSafeArea()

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
        .task(id: song?.artwork) { await loadPalette(for: song) }
        .environment(macPlayerExtras)
        .environment(\.colorScheme, .dark)
        .tint(BoomColor.accent)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Now Playing")
    }

    /// Where the song plays from, in the middle (clear of the window's own buttons at the top left), and on the
    /// right the more menu and the close button.
    private func topBar(_ player: PlayerStore) -> some View {
        ZStack {
            VStack(spacing: 1) {
                Text(player.source.map { "PLAYING FROM \($0.label.uppercased())" } ?? "NOW PLAYING")
                    .font(.system(size: 10, weight: .semibold))
                    .kerning(0.8)
                    .foregroundStyle(BoomColor.textSecondary)
                Text(player.source?.title ?? "Your queue")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(BoomColor.textPrimary)
            }
            .lineLimit(1)
            .padding(.horizontal, 120)
            .accessibilityElement(children: .combine)
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Spacer()
                    Menu {
                        PlayerMoreMenuItems()
                    } label: {
                        glassGlyph("ellipsis")
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("More")
                    .help("More")
                    Button(action: close) {
                        glassGlyph("chevron.down")
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Close Now Playing")
                    .help("Close Now Playing (Esc)")
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    private func glassGlyph(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(BoomColor.textPrimary)
            .frame(width: 36, height: 36)
            .contentShape(Circle())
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
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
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
            Scrubber(player: player)
                .padding(.horizontal, 8)
                .padding(.top, 10)
            TransportRow()
                .padding(.horizontal, 4)
                .padding(.top, 8)
            FailureNotice()
                .padding(.top, 6)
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
                ArtworkView(song.artwork, width: side, height: side * 9 / 16, cornerRadius: 14)
            } else {
                ArtworkView(song?.artwork ?? .empty, width: side, cornerRadius: 14)
            }
        }
        .shadow(color: .black.opacity(0.45), radius: 30, y: 18)
        .accessibilityHidden(true)
    }

    @Environment(\.boomNavigator) private var navigator

    private func loadPalette(for song: Song?) async {
        guard let url = song?.artwork.url(pixelWidth: 96),
              let image = try? await ImagePipeline.shared.image(for: url),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else {
            if !Task.isCancelled { palette = .fallback }
            return
        }
        guard !Task.isCancelled else { return }
        palette = CoverPalette.extract(from: cgImage)
    }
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
            let column = showsSide ? min(max(width * 0.36, 320), 460) : min(460, width - 96)
            HStack(spacing: 64) {
                self.column(column)
                    .frame(width: column)
                if showsSide {
                    side()
                        .frame(maxWidth: 600, maxHeight: .infinity)
                }
            }
            .padding(.horizontal, 48)
            .padding(.bottom, 28)
            .frame(width: width, height: proxy.size.height)
        }
    }
}

/// Beside the cover: the lyrics, large, when the song has some; the queue otherwise.
private struct MacNowPlayingSide: View {
    let player: PlayerStore

    @Environment(PlayerExtras.self) private var extras

    var body: some View {
        let song = player.current?.videoId
        Group {
            switch extras.lyrics(for: song) {
            case .loaded(let lyrics?) where !lyrics.lines.isEmpty:
                LyricsPanel(isLarge: true)
                    .mask(fade)
            case .loading:
                Color.clear
            case .loaded, .failed:
                UpNextView()
                    .padding(.vertical, 12)
                    .background(.black.opacity(0.18), in: .rect(cornerRadius: 18, style: .continuous))
            }
        }
        .animation(.easeInOut(duration: 0.3), value: hasLyrics(song))
        .task(id: song) { await extras.loadLyrics(player) }
    }

    private func hasLyrics(_ song: String?) -> Bool {
        if case .loaded(let lyrics?) = extras.lyrics(for: song) { return !lyrics.lines.isEmpty }
        return false
    }

    /// The lyrics fade out at the top and bottom edges instead of being cut.
    private var fade: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0), .init(color: .black, location: 0.1),
                .init(color: .black, location: 0.85), .init(color: .clear, location: 1),
            ], startPoint: .top, endPoint: .bottom)
    }
}

/// The cover's colours as a soft mesh that drifts slowly, darkened so white text reads on it. Still with Reduce
/// Motion on, and while the window cannot be seen.
private struct CoverBackdrop: View {
    let palette: CoverPalette

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isOnScreen) private var isOnScreen
    /// The moment the mesh is drawn for, moved on by `drift`.
    @State private var time = Date.timeIntervalSinceReferenceDate

    /// Steps a second. The drift is so slow that no pixel changes by more than 2/255 from one step to the next, as
    /// at 30.
    static let stepsPerSecond = 15.0

    /// The mesh is drawn this many times smaller than the window and scaled up: a gradient this smooth looks the same
    /// (within 2 levels a channel), and drawn full size it took about 50 MB.
    static let shrink: CGFloat = 8

    var body: some View {
        GeometryReader { geometry in
            MeshGradient(
                width: 3, height: 3, points: Self.points(at: time), colors: Self.meshColors(palette),
                background: BoomColor.background)
                .frame(width: geometry.size.width / Self.shrink, height: geometry.size.height / Self.shrink)
                .drawingGroup()
                .scaleEffect(Self.shrink, anchor: .topLeading)
        }
        .overlay {
            // Darker towards the foot, where the controls are.
            LinearGradient(
                colors: [.black.opacity(0.05), .black.opacity(0.3), .black.opacity(0.55)],
                startPoint: .top, endPoint: .bottom)
        }
        .accessibilityHidden(true)
        // Not a timeline view: one wakes the whole window at the display's rate however few steps it asks for,
        // which cost a sixth of a core; a sleeping task wakes only for its steps.
        .task(id: reduceMotion || !isOnScreen) { await drift() }
    }

    private func drift() async {
        guard !reduceMotion, isOnScreen else { return }
        while !Task.isCancelled {
            time = Date.timeIntervalSinceReferenceDate
            try? await Task.sleep(for: .seconds(1 / Self.stepsPerSecond))
        }
    }

    /// The mesh's nine points: corners fixed, edge points sliding along their edge, the middle wandering. Each moves
    /// on its own slow period (about 30 to 60 seconds), so the pattern never visibly repeats.
    static func points(at time: TimeInterval) -> [SIMD2<Float>] {
        func wave(_ period: Double, _ phase: Double) -> Float { Float(sin(2 * .pi * time / period + phase)) }
        return [
            [0, 0], [0.5 + 0.22 * wave(37, 0), 0], [1, 0],
            [0, 0.5 + 0.22 * wave(43, 1.3)], [0.5 + 0.2 * wave(31, 2.1), 0.5 + 0.2 * wave(53, 0.4)],
            [1, 0.5 + 0.22 * wave(47, 2.8)],
            [0, 1], [0.5 + 0.22 * wave(59, 1.7), 1], [1, 1],
        ]
    }

    /// The palette's two or three colours spread over the mesh, deeper towards the bottom.
    static func meshColors(_ palette: CoverPalette) -> [Color] {
        let swatches = palette.colors.map { Color(cgColor: $0.cgColor) }
        let a = swatches[0], b = swatches[1 % swatches.count], c = swatches[2 % swatches.count]
        let black = Color.black
        return [
            a.mix(with: black, by: 0.2), b.mix(with: black, by: 0.35), a.mix(with: black, by: 0.45),
            b.mix(with: black, by: 0.4), c.mix(with: black, by: 0.3), a.mix(with: black, by: 0.5),
            c.mix(with: black, by: 0.6), a.mix(with: black, by: 0.6), b.mix(with: black, by: 0.7),
        ]
    }
}
#endif
