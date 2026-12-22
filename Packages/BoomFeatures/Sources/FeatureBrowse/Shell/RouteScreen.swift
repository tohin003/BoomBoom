import BoomDesign
import BoomModels
import SwiftUI

/// The screen for a pushed route.
struct RouteScreen: View {
    let route: BrowseRoute

    var body: some View {
        Group {
            switch route {
            case .page(let endpoint):
                switch endpoint.pageType {
                case .album: AlbumScreen(id: endpoint.browseId)
                case .artist, .userChannel: ArtistScreen(id: endpoint.browseId)
                case .playlist: PlaylistScreen(id: endpoint.browseId)
                case .podcast, .generic: BrowseScreen(source: .endpoint(endpoint))
                }
            case .charts:
                BrowseScreen(source: .charts(country: nil))
            case .moods:
                MoodsScreen()
            case .library(let section):
                LibraryScreen(section: section)
            case .downloads:
                DownloadsScreen()
            case .downloadedCollection(let id):
                DownloadedCollectionScreen(id: id)
            case .topSongs:
                TopSongsScreen()
            case .history:
                HistoryScreen()
            }
        }
        .background(BoomColor.background.ignoresSafeArea())
    }
}
