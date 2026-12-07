import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// The cover of the automatic "My Top 100" playlist, which has no picture of its own.
struct TopCover: View {
    let size: CGFloat

    var body: some View {
        Image(systemName: "chart.bar.fill")
            .font(.system(size: size * 0.4, weight: .semibold))
            .foregroundStyle(BoomColor.onAccent)
            .frame(width: size, height: size)
            .background(
                LinearGradient(
                    colors: [BoomColor.accent, BoomColor.accentDeep], startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: size > 100 ? BoomMetrics.cardRadius : BoomMetrics.coverRadius)
            )
            .accessibilityHidden(true)
    }
}

/// A downloaded collection's cover: its own picture, or `TopCover` for the top list.
struct DownloadedCollectionCover: View {
    let collection: DownloadCollection
    let width: CGFloat

    var body: some View {
        if collection.id == ListeningStore.topCollectionID {
            TopCover(size: width)
        } else {
            ArtworkView(collection.artwork, width: width)
        }
    }
}

/// What the Library shows under Downloads: the "My Top 100" row, and the first of the most played as a shelf. Both
/// come from the phone, so signed in or not, with a connection or not.
struct TopSongsSection: View {
    @Environment(AppServices.self) private var services
    @Environment(\.boomRowInset) private var inset

    var body: some View {
        // Worked out once for both: the list is sorted from every count.
        let top = services.listening.top
        let progress = TopProgress.of(top, store: services.downloads)
        NavigationLink(value: BrowseRoute.topSongs) {
            HStack(spacing: BoomMetrics.rowSpacing) {
                TopCover(size: BoomMetrics.rowCover)
                VStack(alignment: .leading, spacing: 2) {
                    Text(ListeningShelves.topTitle)
                        .font(BoomFont.itemTitle)
                        .foregroundStyle(BoomColor.textPrimary)
                    Text(progress.rowLine(keeps: services.listening.keepsTopDownloaded))
                        .font(BoomFont.itemSubtitle.monospacedDigit())
                        .foregroundStyle(BoomColor.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(BoomColor.textTertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(LibraryRowStyle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens")
        .accessibilityIdentifier("library.top100")
        .padding(.horizontal, inset)
        .frame(minHeight: BoomMetrics.rowCover + 8)

        if let shelf = ListeningShelves.mostListened(top) {
            ShelfView(shelf, songMode: .tracklist(ListeningShelves.mostListenedSource))
                .padding(.top, 20)
                .padding(.bottom, 8)
        }
    }
}
