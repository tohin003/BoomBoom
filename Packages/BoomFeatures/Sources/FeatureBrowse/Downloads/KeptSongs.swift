import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

// What the lists of songs kept on the device share: Downloads, a downloaded album or playlist, and My Top 100.

/// Play and Shuffle over a list of songs, side by side and equally wide.
struct ListPlayButtons: View {
    /// Starts the buttons' accessibility identifiers: "downloads" gives "downloads.play".
    let name: String
    let play: (_ shuffled: Bool) -> Void

    /// A window in the background loses its buttons' tint: black on the grey that is left could not be read.
    @Environment(\.appearsActive) private var isActive

    var body: some View {
        HStack(spacing: 12) {
            Button { play(false) } label: {
                Label("Play", systemImage: "play.fill")
                    .foregroundStyle(isActive ? BoomColor.onAccent : BoomColor.textSecondary)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .tint(BoomColor.accent)
            .accessibilityIdentifier("\(name).play")
            Button { play(true) } label: {
                Label("Shuffle", systemImage: "shuffle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            // The pages' white tint would fill it.
            .tint(nil)
            .accessibilityIdentifier("\(name).shuffle")
        }
        .fontWeight(.semibold)
        .controlSize(.large)
        #if os(macOS)
        .frame(maxWidth: 280, alignment: .leading)
        #endif
    }
}

#if os(iOS)
/// One song kept on the phone or on its way: cover, title, and a line with its artist and what the page counts. A ring
/// at its end fills while it arrives.
struct KeptSongRow: View {
    let song: Song
    var rank: Int?
    /// After the artist: "6.4 MB", "12 plays".
    let fact: String
    let state: DownloadItem.State?
    let mode: DownloadRowMode
    /// Ends in ".row" for each page: "downloads", "top100".
    let name: String

    @Environment(AppServices.self) private var services

    var body: some View {
        HStack(spacing: BoomMetrics.rowSpacing) {
            Button(action: tap) {
                HStack(spacing: BoomMetrics.rowSpacing) {
                    if case .selecting(let isSelected, _) = mode { SelectionMark(isSelected: isSelected) }
                    if let rank {
                        Text("\(rank)")
                            .font(BoomFont.itemTitle.monospacedDigit())
                            .foregroundStyle(BoomColor.textSecondary)
                            .frame(minWidth: 26)
                    }
                    ArtworkView(song.artwork, width: BoomMetrics.rowCover)
                        .overlay { if isCurrent { nowPlaying } }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(song.title)
                                .font(BoomFont.itemTitle)
                                .foregroundStyle(isCurrent ? BoomColor.accent : BoomColor.textPrimary)
                                .lineLimit(1)
                            if song.isExplicit { ExplicitBadge() }
                        }
                        HStack(spacing: 5) {
                            PlaylistBadge(services.playlists.isSaved(song.videoId))
                            Text([song.artistLine, fact].filter { !$0.isEmpty }.joined(separator: " • "))
                                .font(BoomFont.itemSubtitle.monospacedDigit())
                                .foregroundStyle(isFailed ? BoomColor.destructive : BoomColor.textSecondary)
                                .lineLimit(1)
                        }
                    }
                    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                    Spacer(minLength: 0)
                    arriving
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected || isCurrent ? [.isSelected] : [])
            .accessibilityHint(isSelecting ? "Selects it" : "Plays")
            .accessibilityIdentifier("\(name).row")

            if !isSelecting {
                ItemMoreButton(.song(song))
                    .padding(.trailing, -10)
            }
        }
        .frame(minHeight: BoomMetrics.rowCover + 8)
        .itemContextMenu(.song(song))
    }

    /// Nothing once it is here: every song of these pages is, or is on its way.
    @ViewBuilder
    private var arriving: some View {
        switch state {
        case .downloading(let fraction):
            DownloadRing(fraction: fraction, lineWidth: 2.5)
                .frame(width: 18, height: 18)
        case .waiting, .failed:
            DownloadBadge(state, size: 18)
        case .downloaded, nil:
            EmptyView()
        }
    }

    private var isCurrent: Bool { services.player.current?.videoId == song.videoId }

    private var isFailed: Bool {
        if case .failed = state { return true }
        return false
    }

    private var isSelecting: Bool {
        if case .selecting = mode { return true }
        return false
    }

    private var isSelected: Bool {
        if case .selecting(let isSelected, _) = mode { return isSelected }
        return false
    }

    private func tap() {
        switch mode {
        case .normal(let onTap): onTap()
        case .selecting(_, let onToggle): onToggle()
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

extension View {
    /// A native list row on the app's black, with the system's hairline from where its text starts.
    func songListRow() -> some View {
        listRowInsets(EdgeInsets(top: 0, leading: BoomMetrics.margin, bottom: 0, trailing: BoomMetrics.margin))
            .listRowSeparatorTint(BoomColor.separator)
            .listRowBackground(Color.clear)
    }
}
#endif
