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
