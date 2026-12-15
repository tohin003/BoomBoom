import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// "My Top 100": the songs the listener plays most, ranked, and kept on the phone by themselves. Everything on it is
/// on the phone, so it opens with no connection and signed out.
struct TopSongsScreen: View {
    @Environment(AppServices.self) private var services
    @State private var isTitleShown = false

    private var listening: ListeningStore { services.listening }

    var body: some View {
        let top = listening.top
        let songs = top.map(\.song)
        List {
            header(songs: songs, progress: TopProgress.of(top, store: services.downloads))
                .plainListRow()
            if top.isEmpty {
                MessageView(
                    "Nothing here yet", message: "Play some songs and your top 100 builds itself.",
                    systemImage: "chart.bar")
                    .plainListRow()
            } else {
                ForEach(Array(top.enumerated()), id: \.element.id) { index, listen in
                    // A song the listener downloaded themselves stays in the list whatever is kept out.
                    let removal: (() -> Void)? = services.downloads.isStandalone(listen.id)
                        ? nil
                        // Not `downloads.remove`: the next play would bring the song back. Kept out, it stays out.
                        : { listening.keepOut(listen.id) }
                    TopSongRow(rank: index + 1, listen: listen, onRemove: removal) {
                        services.player.play(songs: songs, startAt: index, source: ListeningShelves.topSource)
                    }
                    .padding(.horizontal, BoomMetrics.margin)
                    .plainListRow()
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        if let removal {
                            Button(role: .destructive, action: removal) {
                                Label("Remove from Top 100", systemImage: "minus.circle")
                            }
                            .tint(BoomColor.destructive)
                        }
                    }
                }
            }
            Text("Bengali songs and songs you remove stay out of this list. Download one yourself to let it back in.")
                .font(BoomFont.caption)
                .foregroundStyle(BoomColor.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, BoomMetrics.margin)
                .padding(.vertical, 20)
                .plainListRow()
                .accessibilityIdentifier("top100.footer")
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .onScrolledPast(40) { isTitleShown = $0 }
        .background(BoomColor.background.ignoresSafeArea())
        .headingTitle(ListeningShelves.topTitle, isShown: isTitleShown)
    }

    // MARK: Header

    private func header(songs: [Song], progress: TopProgress) -> some View {
        let keeps = listening.keepsTopDownloaded
        let downloads = services.downloads
        return VStack(alignment: .leading, spacing: 12) {
            Text(ListeningShelves.topTitle)
                .font(BoomFont.pageTitle)
                .foregroundStyle(BoomColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Text("Your most played songs, kept on this \(DeviceText.device).")
                .font(BoomFont.itemSubtitle)
                .foregroundStyle(BoomColor.textSecondary)
            #if os(macOS)
            // Nothing to play yet: the Mac leaves the buttons out rather than greying them.
            let showsButtons = !songs.isEmpty
            #else
            let showsButtons = true
            #endif
            if showsButtons {
                HStack(spacing: 10) {
                    Button {
                        services.player.play(
                            songs: songs, startAt: 0, source: ListeningShelves.topSource, shuffled: false)
                    } label: {
                        Label("Play", systemImage: "play.fill")
                    }
                    .buttonStyle(FilledPillButtonStyle())
                    .accessibilityIdentifier("top100.play")
                    Button {
                        services.player.play(
                            songs: songs, startAt: songs.indices.randomElement() ?? 0,
                            source: ListeningShelves.topSource, shuffled: true)
                    } label: {
                        Label("Shuffle", systemImage: "shuffle")
                    }
                    .buttonStyle(TonalPillButtonStyle())
                    .accessibilityIdentifier("top100.shuffle")
                }
                .disabled(songs.isEmpty)
            }

            VStack(spacing: 0) {
                Toggle(isOn: Binding(get: { listening.keepsTopDownloaded }, set: { listening.keepsTopDownloaded = $0 })) {
                    Text("Keep on this \(DeviceText.device)")
                        .font(BoomFont.itemTitle)
                        .foregroundStyle(BoomColor.textPrimary)
                }
                .tint(BoomColor.accent)
                .frame(minHeight: BoomMetrics.minimumTarget)
                .accessibilityIdentifier("top100.keep")
                BoomColor.separator.frame(height: 0.5)
                Toggle(isOn: Binding(get: { downloads.isMobileDataAllowed }, set: { downloads.isMobileDataAllowed = $0 })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Download \(DeviceText.overMeteredNetwork)")
                            .font(BoomFont.itemTitle)
                            .foregroundStyle(BoomColor.textPrimary)
                        Text("The same setting as in Settings. It applies to all downloads, not only this list.")
                            .font(BoomFont.caption)
                            .foregroundStyle(BoomColor.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(BoomColor.accent)
                .padding(.vertical, 6)
                .accessibilityIdentifier("top100.mobileData")
            }
            .padding(.horizontal, 14)
            .background(BoomColor.surface, in: RoundedRectangle(cornerRadius: BoomMetrics.cardRadius))

            if let line = progress.progressLine(keeps: keeps) {
                HStack(spacing: 8) {
                    if keeps, progress.downloaded < progress.total, !downloads.isWaitingForWiFi {
                        ProgressView().controlSize(.mini).tint(BoomColor.accent)
                    }
                    Text(line)
                        .font(BoomFont.itemSubtitle.monospacedDigit())
                        .foregroundStyle(BoomColor.textSecondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("top100.progress")
            }
            if keeps, downloads.isWaitingForWiFi {
                WiFiWaitingBanner(offersMobileData: false)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, BoomMetrics.margin)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }
}

/// One song of the top list: rank, cover, title, artists with its plays, and the marks.
private struct TopSongRow: View {
    let rank: Int
    let listen: Listen
    let onRemove: (() -> Void)?
    let onPlay: () -> Void

    @Environment(AppServices.self) private var services

    private var song: Song { listen.song }
    private var isCurrent: Bool { services.player.current?.videoId == song.videoId }

    var body: some View {
        HStack(spacing: BoomMetrics.rowSpacing) {
            Button(action: onPlay) {
                HStack(spacing: BoomMetrics.rowSpacing) {
                    Text("\(rank)")
                        .font(.system(.headline, weight: .bold).monospacedDigit())
                        .foregroundStyle(BoomColor.textPrimary)
                        .frame(minWidth: 28)
                    ArtworkView(song.artwork, width: BoomMetrics.rowCover)
                        .overlay { if isCurrent { nowPlaying } }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.title)
                            .font(BoomFont.itemTitle)
                            .foregroundStyle(isCurrent ? BoomColor.accent : BoomColor.textPrimary)
                            .lineLimit(1)
                        HStack(spacing: 5) {
                            SongMarks(song.videoId)
                            Text([song.artistLine, TopSongsText.plays(listen.plays)].filter { !$0.isEmpty }
                                .joined(separator: " • "))
                                .font(BoomFont.itemSubtitle)
                                .foregroundStyle(BoomColor.textSecondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(LibraryRowStyle())
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isCurrent ? [.isSelected] : [])
            .accessibilityHint("Plays the list from this song")
            .accessibilityIdentifier("top100.row")

            Menu {
                menu
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17, weight: .semibold))
                    .moreGlyphTurn()
                    .foregroundStyle(BoomColor.textSecondary)
                    .frame(width: BoomMetrics.minimumTarget, height: BoomMetrics.minimumTarget)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("More actions for \(song.title)")
            .padding(.trailing, -10)
        }
        .padding(.vertical, 4)
        .contextMenu { menu }
    }

    @ViewBuilder
    private var menu: some View {
        ItemMenu(.song(song))
        if let onRemove {
            Section {
                Button("Remove from Top 100", systemImage: "minus.circle", role: .destructive, action: onRemove)
            }
        }
    }

    private var nowPlaying: some View {
        ZStack {
            Color.black.opacity(0.45)
            NowPlayingBars(isAnimating: services.player.isPlayingOrAboutTo)
                .frame(width: 18, height: 16)
        }
        .clipShape(RoundedRectangle(cornerRadius: BoomMetrics.coverRadius))
    }
}
