import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

#if os(iOS)
/// The iPhone's full player, on the cover's own colours: where the song plays from, the cover, title, position and
/// controls, and at the foot the lyrics, sound, AirPlay, sleep timer and Up Next. Lyrics, Up Next and Related take the
/// cover's place, and the cover shrinks to a thumbnail beside the title.
///
/// The app presents it over its frame. It closes itself with its grabber and when nothing is queued any more, and the
/// navigator closes it before it opens a page.
public struct PlayerScreen: View {
    @Binding private var panel: NowPlayingPanel?

    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss
    @State private var extras = PlayerExtras()

    /// The space either side of everything but the lists.
    static let margin: CGFloat = 24

    /// - Parameter panel: What has the cover's place; nil while the cover does.
    public init(panel: Binding<NowPlayingPanel?>) {
        _panel = panel
    }

    public var body: some View {
        let player = services.player
        VStack(spacing: 0) {
            PlayerHeader()
                .padding(.bottom, 8)
            PlayerStage(panel: $panel)
            VStack(spacing: 0) {
                PositionRow()
                    .padding(.top, 10)
                TransportRow()
                    .padding(.vertical, 10)
                PlayerFoot(panel: $panel)
            }
            .playerTextSize()
            .padding(.horizontal, Self.margin)
            .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            CoverBackdrop()
                // The lists stand where the mesh is lightest.
                .overlay { Color.black.opacity(panel == nil ? 0 : 0.2).ignoresSafeArea() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player")
        .environment(extras)
        .task(id: player.current?.artwork) { await CoverColors.shared.load(player.current?.artwork) }
        .onChange(of: player.queue.isEmpty) { _, isEmpty in if isEmpty { dismiss() } }
        .environment(\.colorScheme, .dark)
    }
}

extension View {
    /// The player's own texts stop growing here: beyond it they no longer fit beside each other. Its lists do not stop.
    fileprivate func playerTextSize() -> some View { dynamicTypeSize(...DynamicTypeSize.xxLarge) }
}

// MARK: Header

private struct PlayerHeader: View {
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss
    @Environment(\.boomNavigator) private var navigator

    var body: some View {
        let player = services.player
        VStack(spacing: 0) {
            Button { dismiss() } label: {
                Capsule()
                    .fill(.white.opacity(0.4))
                    .frame(width: 36, height: 5)
                    .frame(width: 120, height: 22)
                    .contentShape(Rectangle().inset(by: -10))
            }
            .buttonStyle(PressButtonStyle())
            .accessibilityLabel("Close player")
            if let endpoint = player.source?.endpoint {
                Button { navigator.open(endpoint) } label: { source(player) }
                    .buttonStyle(PressButtonStyle())
                    .accessibilityHint("Opens it")
            } else {
                source(player)
            }
        }
        .playerTextSize()
    }

    private func source(_ player: PlayerStore) -> some View {
        Text(player.playingFrom)
            .font(.footnote)
            .foregroundStyle(BoomColor.textSecondary)
            .lineLimit(1)
            .padding(.horizontal, PlayerScreen.margin)
            .frame(minHeight: 28)
            .contentShape(Rectangle())
    }
}

// MARK: Cover, title and what takes the cover's place

/// The part between the header and the controls. The one cover and the one title move: the cover large with the title
/// under it, or both at the top with a list below.
private struct PlayerStage: View {
    @Binding var panel: NowPlayingPanel?

    @Environment(AppServices.self) private var services

    private static let titleHeight: CGFloat = 56
    private static let thumbnail: CGFloat = 56

    var body: some View {
        let isOpen = panel != nil
        let margin = PlayerScreen.margin
        GeometryReader { proxy in
            let room = proxy.size
            let coverRoom = room.height - Self.titleHeight - 8
            let side = max(80, min(room.width - 2 * margin, coverRoom - 24))
            ZStack(alignment: .topLeading) {
                if let shown = panel {
                    PlayerList(shown: shown, panel: $panel)
                        .padding(.top, Self.thumbnail + 14)
                        // Not before the cover has made room, and gone before it comes back.
                        .transition(.asymmetric(
                            insertion: .opacity.animation(.easeOut(duration: 0.25).delay(0.15)),
                            removal: .opacity.animation(.easeOut(duration: 0.1))))
                }
                CoverCarousel(
                    side: isOpen ? Self.thumbnail : side, reach: (room.width + side) / 2 + 8,
                    showCover: isOpen ? { withAnimation(panelSpring) { panel = nil } } : nil)
                    .position(
                        x: isOpen ? margin + Self.thumbnail / 2 : room.width / 2,
                        y: isOpen ? Self.thumbnail / 2 : coverRoom / 2)
                TitleBlock()
                    .playerTextSize()
                    .frame(height: Self.titleHeight)
                    .padding(.leading, isOpen ? margin + Self.thumbnail + 12 : margin)
                    .padding(.trailing, margin)
                    .offset(y: isOpen ? 0 : room.height - Self.titleHeight)
            }
        }
    }
}

/// How the cover gives its place to a list and takes it back.
private let panelSpring = Animation.spring(duration: panelSpringDuration, bounce: 0.08)
private let panelSpringDuration = 0.42

/// The lyrics, or Up Next and Related with the switch between them. Fades out at both ends.
private struct PlayerList: View {
    let shown: NowPlayingPanel
    @Binding var panel: NowPlayingPanel?

    @Environment(AppServices.self) private var services
    @Environment(PlayerExtras.self) private var extras

    var body: some View {
        let player = services.player
        VStack(spacing: 4) {
            if shown != .lyrics {
                HStack(spacing: 12) {
                    Picker("Show", selection: Binding(get: { shown }, set: { panel = $0 })) {
                        ForEach([NowPlayingPanel.upNext, .related], id: \.self) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .sensoryFeedback(.selection, trigger: shown)
                    if shown == .upNext, !player.upNext.isEmpty {
                        Button("Clear") { withAnimation { player.clearUpNext() } }
                            .font(BoomFont.button)
                            .foregroundStyle(BoomColor.textPrimary)
                            .frame(minHeight: BoomMetrics.minimumTarget)
                            .contentShape(Rectangle())
                            .buttonStyle(PressButtonStyle())
                            .accessibilityLabel("Clear up next")
                    }
                }
                .playerTextSize()
                .frame(height: BoomMetrics.minimumTarget)
                .padding(.horizontal, PlayerScreen.margin)
            }
            Group {
                switch shown {
                case .upNext: UpNextView()
                case .lyrics: LyricsPanel()
                case .related: RelatedPanel()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 16)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 32)
                }
            }
        }
        .onAppear { extras.movesUntil = .now + .seconds(panelSpringDuration) }
    }
}
#endif

/// The player's "more" menu: dislike, radio, playlists, download, album, artist, share, sleep timer, equaliser. The Mac's bar
/// and Now Playing draw their own button around the same items.
struct PlayerMoreMenuItems: View {
    @Environment(AppServices.self) private var services
    @Environment(\.boomNavigator) private var navigator

    var body: some View {
        let player = services.player
        if let song = player.current {
            RateButton(status: .dislike)
            Button("Start radio", systemImage: "dot.radiowaves.left.and.right") { player.startRadio(from: song) }
            Button("Save to playlist", systemImage: "text.badge.plus") { navigator.addToPlaylist([song]) }
            downloadButton(song)
            if let albumID = song.album?.id {
                Button("Go to album", systemImage: "square.stack") {
                    navigator.open(BrowseEndpoint(browseId: albumID, pageType: .album))
                }
            }
            if let artistID = song.firstLinkedArtist?.id {
                Button("Go to artist", systemImage: "person") {
                    navigator.open(BrowseEndpoint(browseId: artistID, pageType: .artist))
                }
            }
            if let url = song.shareURL {
                ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
            }
        }
        Menu {
            SleepTimerMenuItems(player: player)
        } label: {
            Label("Sleep timer", systemImage: "moon.zzz")
        }
        Button("Equaliser", systemImage: "slider.vertical.3") { navigator.openEqualizer() }
    }

    /// "Download", or "Remove download" once the song is kept or on its way.
    @ViewBuilder
    private func downloadButton(_ song: Song) -> some View {
        let downloads = services.downloads
        switch downloads.state(of: song.videoId) {
        case nil, .failed:
            Button("Download", systemImage: "arrow.down.circle") { downloads.download(song) }
        case .waiting, .downloading, .downloaded:
            Button("Remove download", systemImage: "trash", role: .destructive) {
                services.listening.removeDownloads([song.videoId])
            }
        }
    }
}

// MARK: Title and rating

/// The song's title and artist, with like and the "more" menu beside them.
struct TitleBlock: View {
    @Environment(AppServices.self) private var services
    @Environment(\.boomNavigator) private var navigator

    #if os(macOS)
    private static let titleFont = Font.title2.weight(.semibold)
    #else
    private static let titleFont = Font.title3.weight(.semibold)
    #endif

    var body: some View {
        let song = services.player.current
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                MarqueeText(text: song?.title ?? "", font: Self.titleFont)
                    .accessibilityIdentifier("player.title")
                HStack(spacing: 6) {
                    artistLine(song)
                    if let song { SongMarks(song.videoId, size: 14) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 10) {
                RateButton(status: .like)
                    .labelStyle(QuietRoundLabelStyle())
                    .buttonStyle(PressScaleStyle())
                Menu {
                    PlayerMoreMenuItems()
                } label: {
                    Label("More", systemImage: "ellipsis")
                        .labelStyle(QuietRoundLabelStyle())
                        .foregroundStyle(BoomColor.textPrimary)
                }
                .accessibilityLabel("More")
                #if os(macOS)
                // The Mac draws a menu as a bordered pop-up button with a chevron; here it is just its glyph.
                .menuStyle(.button)
                .buttonStyle(PressScaleStyle())
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More")
                #endif
            }
        }
    }

    @ViewBuilder
    private func artistLine(_ song: Song?) -> some View {
        let text = Text(song?.artistLine ?? "")
            .font(.title3)
            .foregroundStyle(BoomColor.textSecondary)
            .lineLimit(1)
        if let song, let artistID = song.firstLinkedArtist?.id {
            Button {
                navigator.open(BrowseEndpoint(browseId: artistID, pageType: .artist))
            } label: { text }
                .buttonStyle(PressButtonStyle())
                .accessibilityHint("Opens the artist")
        } else {
            text
        }
    }
}

/// Like or dislike for the playing song, as a button of the title or an entry of the "more" menu.
private struct RateButton: View {
    let status: LikeStatus

    @Environment(AppServices.self) private var services
    @Environment(\.boomNavigator) private var navigator

    var body: some View {
        let player = services.player
        let isOn = player.likeStatus == status
        let isLike = status == .like
        Button {
            // A rating needs an account: signed out, it would only flip and silently flip back.
            guard services.session.isSignedIn else { return navigator.signIn() }
            player.setLike(isOn ? .indifferent : status)
        } label: {
            Label(isLike ? "Like" : isOn ? "Remove dislike" : "Dislike",
                  systemImage: (isLike ? "hand.thumbsup" : "hand.thumbsdown") + (isOn ? ".fill" : ""))
                .foregroundStyle(isOn ? BoomColor.accent : BoomColor.textPrimary)
                .contentTransition(.symbolEffect(.replace))
        }
        .sensoryFeedback(.impact(weight: .light), trigger: isOn) { _, new in new }
        .disabled(player.current == nil)
        .accessibilityLabel(isLike ? "Like" : "Dislike")
        .accessibilityAddTraits(isOn ? .isSelected : [])
        #if os(macOS)
        .help(isLike ? (isOn ? "Remove like" : "Like") : "")
        #endif
    }
}

/// A glyph on a quiet round.
private struct QuietRoundLabelStyle: LabelStyle {
    #if os(macOS)
    private static let diameter: CGFloat = 30
    #else
    private static let diameter: CGFloat = 34
    #endif

    func makeBody(configuration: Configuration) -> some View {
        configuration.icon
            .font(.system(size: Self.diameter * 0.47, weight: .medium))
            .frame(width: Self.diameter, height: Self.diameter)
            .background(.white.opacity(0.14), in: Circle())
            .contentShape(Rectangle().inset(by: -5))
    }
}

// MARK: Position and controls

/// The scrubber, or in its place what went wrong with the song: nothing around it moves.
struct PositionRow: View {
    @Environment(AppServices.self) private var services

    var body: some View {
        let player = services.player
        let failure = player.status.failureMessage
        Scrubber(player: player)
            .opacity(failure == nil ? 1 : 0)
            .accessibilityHidden(failure != nil)
            .overlay {
                if let failure {
                    HStack(spacing: 12) {
                        Text(failure)
                            .font(.subheadline)
                            .foregroundStyle(BoomColor.textPrimary)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Retry") { player.retry() }
                            .buttonStyle(TonalPillButtonStyle())
                    }
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.2), value: failure)
    }
}

struct TransportRow: View {
    @Environment(AppServices.self) private var services

    #if os(macOS)
    private static let skip: CGFloat = 24, mode: CGFloat = 16
    #else
    private static let skip: CGFloat = 30, mode: CGFloat = 20
    #endif

    var body: some View {
        let player = services.player
        HStack(spacing: 0) {
            IconButton(
                systemName: "shuffle", label: player.isShuffled ? "Shuffle on" : "Shuffle off", size: Self.mode,
                weight: .medium, tint: player.isShuffled ? BoomColor.accent : BoomColor.textPrimary
            ) { player.toggleShuffle() }
                .sensoryFeedback(.selection, trigger: player.isShuffled)
            Spacer(minLength: 0)
            IconButton(systemName: "backward.fill", label: "Previous", size: Self.skip) { player.previous() }
                .disabled(player.current == nil)
            Spacer(minLength: 0)
            BigPlayButton(player: player)
            Spacer(minLength: 0)
            IconButton(systemName: "forward.fill", label: "Next", size: Self.skip) { player.next() }
                .disabled(!player.hasNext)
                .opacity(player.hasNext ? 1 : 0.35)
            Spacer(minLength: 0)
            IconButton(
                systemName: player.repeatMode == .once ? "repeat.1" : "repeat", label: repeatLabel(player.repeatMode),
                size: Self.mode, weight: .medium,
                tint: player.repeatMode == .off ? BoomColor.textPrimary : BoomColor.accent
            ) { player.cycleRepeatMode() }
                .contentTransition(.symbolEffect(.replace))
                .sensoryFeedback(.selection, trigger: player.repeatMode)
        }
        // The glyphs of the ends stand on the scrubber's ends, not their targets.
        .padding(.horizontal, (Self.mode - BoomMetrics.minimumTarget) / 2 + 2)
    }

    private func repeatLabel(_ mode: RepeatMode) -> String {
        switch mode {
        case .off: "Repeat off"
        case .forever: "Repeat this song"
        case .once: "Repeat once"
        }
    }
}

struct BigPlayButton: View {
    let player: PlayerStore

    @State private var taps = 0

    #if os(macOS)
    private static let glyph: CGFloat = 36, target: CGFloat = 56
    #else
    private static let glyph: CGFloat = 46, target: CGFloat = 72
    #endif

    var body: some View {
        Button {
            taps += 1
            player.togglePlayPause()
        } label: {
            PlayGlyph(player: player, size: Self.glyph)
                .frame(width: Self.target, height: Self.target)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle(scale: 0.9))
        .sensoryFeedback(.impact(weight: .light), trigger: taps)
        .modifier(PlayButtonWords(player: player))
    }
}

/// What a play/pause button shows: the glyph, or in its place a spinner while the song is on its way.
struct PlayGlyph: View {
    let player: PlayerStore
    let size: CGFloat

    var body: some View {
        let isWaiting = player.status.isWaiting
        Image(systemName: player.status.isFailure ? "arrow.clockwise" : player.isPlayingOrAboutTo ? "pause.fill" : "play.fill")
            .font(.system(size: size, weight: player.status.isFailure ? .semibold : .regular))
            .foregroundStyle(BoomColor.textPrimary)
            .contentTransition(.symbolEffect(.replace))
            .opacity(isWaiting ? 0 : 1)
            .overlay {
                if isWaiting {
                    ProgressView()
                        .controlSize(size > 30 ? .large : size > 16 ? .regular : .small)
                        .tint(.white)
                }
            }
    }
}

/// A play/pause button in words, and on the Mac its tooltip.
struct PlayButtonWords: ViewModifier {
    let player: PlayerStore

    func body(content: Content) -> some View {
        let text = player.status.isFailure ? "Retry" : player.isPlayingOrAboutTo ? "Pause" : "Play"
        content
            .accessibilityLabel(text)
            // The spinner in the glyph's place: the song is on its way, not yet heard.
            .accessibilityValue(player.status.isWaiting ? "Loading" : "")
            #if os(macOS)
            .help(player.status.isFailure ? "Try the song again" : text)
            #endif
    }
}

// MARK: Foot

#if os(iOS)
/// Lyrics, equaliser, AirPlay, sleep timer and Up Next. The open one has a white round behind its glyph.
private struct PlayerFoot: View {
    @Binding var panel: NowPlayingPanel?

    @Environment(AppServices.self) private var services
    @Environment(\.boomNavigator) private var navigator

    var body: some View {
        let isEqualizerOn = services.equalizer.settings.isEnabled
        HStack(spacing: 0) {
            panelButton(.lyrics, systemName: "quote.bubble", isOpen: panel == .lyrics)
            Spacer(minLength: 0)
            IconButton(
                systemName: "slider.vertical.3", label: isEqualizerOn ? "Sound, equaliser on" : "Sound, equaliser off",
                size: 19, tint: isEqualizerOn ? BoomColor.accent : BoomColor.textSecondary
            ) { navigator.openEqualizer() }
            Spacer(minLength: 0)
            RoutePickerButton()
                .frame(width: BoomMetrics.minimumTarget, height: BoomMetrics.minimumTarget)
                .accessibilityLabel("AirPlay and Bluetooth")
            Spacer(minLength: 0)
            SleepTimerButton(player: services.player)
            Spacer(minLength: 0)
            panelButton(.upNext, systemName: "list.bullet", isOpen: panel == .upNext || panel == .related)
        }
        .sensoryFeedback(.selection, trigger: panel == nil)
        .padding(.horizontal, -8)
    }

    private func panelButton(_ item: NowPlayingPanel, systemName: String, isOpen: Bool) -> some View {
        Button {
            withAnimation(panelSpring) { panel = isOpen ? nil : item }
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 19, weight: isOpen ? .semibold : .regular))
                .foregroundStyle(isOpen ? Color.black : BoomColor.textSecondary)
                .frame(width: 36, height: 36)
                .background(.white.opacity(isOpen ? 0.9 : 0), in: Circle())
                .frame(width: BoomMetrics.minimumTarget, height: BoomMetrics.minimumTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(item.name)
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }
}

private struct SleepTimerButton: View {
    let player: PlayerStore

    var body: some View {
        let isSet = player.sleepTimer != nil
        Menu {
            SleepTimerMenuItems(player: player)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isSet ? "moon.zzz.fill" : "moon.zzz")
                    .font(.system(size: 19))
                switch player.sleepTimer {
                case .at(let date):
                    Text(timerInterval: Date.now...max(date, Date.now), countsDown: true, showsHours: false)
                        .font(BoomFont.time)
                        .frame(minWidth: 34)
                case .endOfSong:
                    Text("End").font(BoomFont.time)
                case nil:
                    EmptyView()
                }
            }
            .foregroundStyle(isSet ? BoomColor.accent : BoomColor.textSecondary)
            .frame(minWidth: BoomMetrics.minimumTarget, minHeight: BoomMetrics.minimumTarget)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(isSet ? "Sleep timer on" : "Sleep timer")
    }
}
#endif
