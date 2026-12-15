import AppKit
import BoomModels
import Foundation

/// Invented songs with covers drawn here and kept as files, so the demo runs without a network.
enum DemoMusic {
    /// (title, artist, two colours of the cover's gradient as 0xRRGGBB). The last cover is grey on purpose: it gets
    /// the brand's yellows.
    private static let catalogue: [(String, String, UInt32, UInt32)] = [
        ("Neon Harbour", "Mira Vale", 0xFF2D95, 0xFF8A00),
        ("Everything We Said at the Northern Sea", "The Lowlight Club", 0x00C2C7, 0x2340D9),
        ("Copper Weather", "Kasper Rhodes", 0xE0211B, 0xFFB000),
        ("Velvet Kites", "Juniper & Ash", 0x7B2FF7, 0x1ED760),
        ("Paper Static", "Oda Finch", 0x8A8A8E, 0x3A3A3C),
    ]

    static func songs() -> [Song] {
        let folder = FileManager.default.temporaryDirectory.appending(path: "BoomNotchDemo")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return catalogue.enumerated().map { index, entry in
            let url = folder.appending(path: "cover-\(index).png")
            if !FileManager.default.fileExists(atPath: url.path()) { drawCover(top: entry.2, bottom: entry.3, to: url) }
            return Song(
                videoId: "demo\(index)", title: entry.0, artists: [ArtistRef(name: entry.1)],
                duration: TimeInterval(180 + index * 23),
                artwork: Artwork(thumbnails: [Thumbnail(url: url, width: 600, height: 600)]))
        }
    }

    /// A diagonal gradient with a pale sun and a dark band, like an album cover.
    private static func drawCover(top: UInt32, bottom: UInt32, to url: URL) {
        let side = 600
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return }
        func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
            CGColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
        }
        let size = CGFloat(side)
        if let gradient = CGGradient(colorsSpace: space, colors: [color(top), color(bottom)] as CFArray, locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: size), end: CGPoint(x: size, y: 0), options: [])
        }
        context.setFillColor(CGColor(gray: 1, alpha: 0.25))
        context.fillEllipse(in: CGRect(x: size * 0.42, y: size * 0.38, width: size * 0.42, height: size * 0.42))
        context.setFillColor(CGColor(gray: 0, alpha: 0.22))
        context.fill(CGRect(x: 0, y: size * 0.2, width: size, height: size * 0.07))
        guard let image = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { return }
        try? data.write(to: url)
    }
}

/// Just enough of a data source for the player: every radio is the demo's songs.
struct DemoAPI: MusicAPI {
    let songs: [Song]

    func watchQueue(_ endpoint: WatchEndpoint) async throws -> WatchQueue {
        WatchQueue(songs: songs, currentIndex: 0, continuation: nil)
    }
    func watchQueueContinuation(_ token: String) async throws -> SongsContinuation {
        SongsContinuation(songs: [], continuation: nil)
    }
    func rate(videoId: String, _ status: LikeStatus) async throws {}

    func searchSuggestions(_ input: String) async throws -> [SearchSuggestion] { [] }
    func search(_ query: String, filter: SearchFilter?) async throws -> SearchResults { SearchResults(query: query) }
    func searchContinuation(_ token: String) async throws -> SongsOrItemsContinuation {
        SongsOrItemsContinuation(items: [], continuation: nil)
    }
    func home(chip: Chip?) async throws -> BrowsePage { BrowsePage() }
    func explore() async throws -> BrowsePage { BrowsePage() }
    func charts(country: String?) async throws -> BrowsePage { BrowsePage() }
    func moodsAndGenres() async throws -> [ChipGroup] { [] }
    func browse(_ endpoint: BrowseEndpoint) async throws -> BrowsePage { BrowsePage() }
    func browseContinuation(_ token: String) async throws -> BrowsePage { BrowsePage() }
    func album(id: String) async throws -> AlbumPage { throw MusicAPIError.unreadable("not in the demo") }
    func artist(id: String) async throws -> ArtistPage { throw MusicAPIError.unreadable("not in the demo") }
    func playlist(id: String) async throws -> PlaylistPage { throw MusicAPIError.unreadable("not in the demo") }
    func playlistContinuation(_ token: String) async throws -> SongsContinuation {
        SongsContinuation(songs: [], continuation: nil)
    }
    func lyrics(browseId: String) async throws -> Lyrics { throw MusicAPIError.unreadable("not in the demo") }
    func related(browseId: String) async throws -> [Shelf] { [] }
    func account() async throws -> Account? { nil }
    func library(_ section: LibrarySection) async throws -> BrowsePage { BrowsePage() }
    func likedSongs() async throws -> PlaylistPage { throw MusicAPIError.signedOut }
    func history() async throws -> BrowsePage { BrowsePage() }
    func ratePlaylist(id: String, _ status: LikeStatus) async throws {}
    func subscribe(channelId: String, _ subscribed: Bool) async throws {}
    func sendLibraryFeedback(token: String) async throws {}
    func createPlaylist(title: String, description: String, privacy: PlaylistPrivacy, videoIds: [String])
        async throws -> String { "PLdemo" }
    func deletePlaylist(id: String) async throws {}
    func editPlaylist(id: String, title: String?, description: String?, privacy: PlaylistPrivacy?) async throws {}
    func addToPlaylist(id: String, videoIds: [String]) async throws {}
    func removeFromPlaylist(id: String, songs: [Song]) async throws {}
}
