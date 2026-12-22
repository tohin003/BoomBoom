import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// The music related to the playing song, in shelves as on a page.
struct RelatedPanel: View {
    @Environment(AppServices.self) private var services
    @Environment(PlayerExtras.self) private var extras

    var body: some View {
        let player = services.player
        let song = player.current?.videoId
        Group {
            switch extras.related(for: song) {
            case .loading:
                ProgressView().tint(BoomColor.textSecondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed:
                PanelMessage(systemImage: "wifi.exclamationmark", text: "Couldn't load related music") {
                    Task { await extras.loadRelated(player) }
                }
            case .loaded(let shelves):
                if shelves.isEmpty {
                    PanelMessage(text: "There is nothing related to this song.")
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: BoomMetrics.shelfSpacing) {
                            ForEach(shelves) { ShelfView($0) }
                        }
                        .padding(.vertical, 20)
                        .padding(.bottom, 24)
                        #if os(iOS)
                        // The player's margin is wider than a page's.
                        .padding(.horizontal, PlayerScreen.margin - BoomMetrics.margin)
                        #endif
                    }
                    .scrollIndicators(.hidden)
                }
            }
        }
        .task(id: song) { await extras.loadRelated(player) }
    }
}
