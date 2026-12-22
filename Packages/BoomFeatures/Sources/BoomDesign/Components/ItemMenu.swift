import BoomModels
import BoomPlayer
import SwiftUI

/// The entries of an item's menu: Play next, Add to queue and Download; Start radio, Save to playlist, library and
/// Like; Go to album, Go to artist and Share; last, what removes. Used by `ItemMoreButton` (the ellipsis) and by `.itemContextMenu(_:)` (long press).
public struct ItemMenu: View {
    private let item: MusicItem
    private let likeOverride: Binding<LikeStatus?>?

    @Environment(AppServices.self) private var services
    @Environment(\.boomNavigator) private var navigator

    /// - Parameter likeOverride: Where a row keeps a rating made from this menu, so the next opening shows it.
    public init(_ item: MusicItem, likeOverride: Binding<LikeStatus?>? = nil) {
        self.item = item
        self.likeOverride = likeOverride
    }

    private var actions: ItemActions { ItemActions(services: services, navigator: navigator) }

    public var body: some View {
        quickActions
        Section {
            Button(DeviceText.title("Start radio"), systemImage: "dot.radiowaves.left.and.right") {
                actions.startRadio(item)
            }
            if item.song != nil || isAlbumOrPlaylist {
                Button(DeviceText.title("Save to playlist"), systemImage: "text.badge.plus") {
                    let item = item
                    let actions = actions
                    let navigator = navigator
                    Task {
                        let songs = await actions.tracks(of: item)
                        if !songs.isEmpty { navigator.addToPlaylist(songs) }
                    }
                }
            }
            if let song = item.song {
                libraryButton(song)
                likeButton(song)
            }
        }
        Section {
            if let album = albumRef, let id = album.id {
                Button(DeviceText.title("Go to album"), systemImage: "square.stack") {
                    navigator.open(BrowseEndpoint(browseId: id, pageType: .album))
                }
            }
            let artists = linkedArtists
            if artists.count == 1, let artist = artists.first, let id = artist.id {
                Button(DeviceText.title("Go to artist"), systemImage: "person") {
                    navigator.open(BrowseEndpoint(browseId: id, pageType: .artist))
                }
            } else if artists.count > 1 {
                Menu(DeviceText.title("Go to artist"), systemImage: "person") {
                    ForEach(artists, id: \.self) { artist in
                        Button(artist.name) {
                            if let id = artist.id { navigator.open(BrowseEndpoint(browseId: id, pageType: .artist)) }
                        }
                    }
                }
            }
            if let url = item.shareURL {
                ShareLink(item: url, subject: Text(item.title)) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
            }
        }
        if let removeDownload {
            Section {
                Button(DeviceText.title("Remove download"), systemImage: "trash", role: .destructive, action: removeDownload)
            }
        }
    }

    /// The three used most: side by side on the iPhone, plain items on the Mac.
    @ViewBuilder
    private var quickActions: some View {
        #if os(iOS)
        ControlGroup { quickButtons }
        #else
        Section { quickButtons }
        #endif
    }

    @ViewBuilder
    private var quickButtons: some View {
        Button(DeviceText.title("Play next"), systemImage: "text.line.first.and.arrowtriangle.forward") {
            actions.enqueue(item, next: true)
        }
        Button(DeviceText.title("Add to queue"), systemImage: "text.line.last.and.arrowtriangle.forward") {
            actions.enqueue(item, next: false)
        }
        downloadButton
    }

    private var isAlbumOrPlaylist: Bool {
        switch item {
        case .album, .playlist: true
        case .song, .artist: false
        }
    }

    /// "Download", or what can be done about one that failed or is still being gathered. Nothing once the song (or the
    /// album or playlist) is kept or on its way: then `removeDownload` is there.
    @ViewBuilder
    private var downloadButton: some View {
        let downloads = services.downloads
        switch item {
        case .song(let song) where song.isAvailable:
            switch downloads.state(of: song.videoId) {
            case nil:
                Button("Download", systemImage: "arrow.down.circle") { downloads.download(song) }
            case .failed:
                Button(DeviceText.title("Try the download again"), systemImage: "arrow.clockwise") { downloads.download(song) }
            case .waiting, .downloading, .downloaded:
                EmptyView()
            }
        case .album(let album):
            collectionButton(.album, id: album.id)
        case .playlist(let playlist):
            collectionButton(.playlist, id: playlist.id)
        case .song, .artist:
            EmptyView()
        }
    }

    @ViewBuilder
    private func collectionButton(_ kind: DownloadCollection.Kind, id: String) -> some View {
        let downloads = services.downloads
        let collector = DownloadCollector.shared
        if collector.isCollecting(id) {
            Button(DeviceText.title("Stop downloading"), systemImage: "xmark.circle") { collector.cancel(id) }
        } else if !isKept(id) {
            Button("Download", systemImage: "arrow.down.circle") {
                collector.download(kind, id: id, api: services.api, store: downloads)
            }
        }
    }

    private func isKept(_ id: String) -> Bool {
        let id = DownloadCollector.key(id)
        return services.downloads.collections.contains { $0.id == id }
    }

    /// Takes the download away; nil when there is none.
    private var removeDownload: (() -> Void)? {
        let services = services
        switch item {
        case .song(let song):
            guard song.isAvailable, services.downloads.state(of: song.videoId) != nil else { return nil }
            return { services.listening.removeDownloads([song.videoId]) }
        case .album(let album):
            return removeCollection(album.id)
        case .playlist(let playlist):
            return removeCollection(playlist.id)
        case .artist:
            return nil
        }
    }

    private func removeCollection(_ id: String) -> (() -> Void)? {
        guard !DownloadCollector.shared.isCollecting(id), isKept(id) else { return nil }
        let downloads = services.downloads
        return { downloads.removeCollection(DownloadCollector.key(id)) }
    }

    /// Only for songs whose listing said how to switch it.
    @ViewBuilder
    private func libraryButton(_ song: Song) -> some View {
        if let tokens = song.libraryTokens, services.session.isSignedIn {
            let change = LibraryChanges.Key(videoId: song.videoId, session: services.session.revision)
            let isIn = LibraryChanges.shared.isInLibrary[change] ?? tokens.isInLibrary
            if let token = isIn ? tokens.remove : tokens.add {
                Button(
                    DeviceText.title(isIn ? "Remove from library" : "Add to library"),
                    systemImage: isIn ? "minus.circle" : "plus.circle"
                ) {
                    LibraryChanges.shared.switchTo(!isIn, change, token: token, api: services.api)
                }
            }
        }
    }

    private var albumRef: AlbumRef? {
        item.song?.album
    }

    /// The artists that have a page to open.
    private var linkedArtists: [ArtistRef] {
        switch item {
        case .song(let song): song.artists.filter { $0.id != nil }
        case .album(let album): album.artists.filter { $0.id != nil }
        case .artist, .playlist: []
        }
    }

    @ViewBuilder
    private func likeButton(_ song: Song) -> some View {
        let isCurrent = services.player.current?.videoId == song.videoId
        let status = isCurrent ? services.player.likeStatus : (likeOverride?.wrappedValue ?? song.likeStatus)
        let liked = status == .like
        Button(liked ? DeviceText.title("Remove like") : "Like", systemImage: liked ? "hand.thumbsup.fill" : "hand.thumbsup") {
            // A rating needs an account: signed out, it would only flip and silently flip back.
            guard services.session.isSignedIn else { return navigator.signIn() }
            let newStatus: LikeStatus = liked ? .indifferent : .like
            likeOverride?.wrappedValue = newStatus
            if isCurrent {
                services.player.setLike(newStatus)
            } else {
                let api = services.api
                let override = likeOverride
                let request = RatingRequests.begin(song.videoId)
                Task {
                    do {
                        try await api.rate(videoId: song.videoId, newStatus)
                    } catch {
                        // A newer rating of the song decides what shows; only the newest refusal puts this one back.
                        if RatingRequests.isNewest(request, for: song.videoId) { override?.wrappedValue = status }
                    }
                    RatingRequests.end(request, for: song.videoId)
                }
            }
        }
    }
}

/// What menus switched in the library since the lists on screen were loaded, by song and by the account's session.
@MainActor
@Observable
private final class LibraryChanges {
    struct Key: Hashable {
        var videoId: String
        var session: Int
    }

    static let shared = LibraryChanges()
    private(set) var isInLibrary: [Key: Bool] = [:]
    /// The newest request of each song: they go out one after the other, in the order of the taps.
    @ObservationIgnored private var requests: [Key: Task<Void, Never>] = [:]

    func switchTo(_ isIn: Bool, _ key: Key, token: String, api: any MusicAPI) {
        isInLibrary[key] = isIn
        let before = requests[key]
        requests[key] = Task {
            await before?.value
            do {
                try await api.sendLibraryFeedback(token: token)
            } catch {
                if isInLibrary[key] == isIn { isInLibrary[key] = !isIn }
            }
        }
    }
}

/// The newest rating sent from a menu for each song that has one on its way.
@MainActor
private enum RatingRequests {
    private static var newest: [String: Int] = [:]
    private static var count = 0

    static func begin(_ videoId: String) -> Int {
        count += 1
        newest[videoId] = count
        return count
    }

    static func isNewest(_ request: Int, for videoId: String) -> Bool {
        newest[videoId] == request
    }

    static func end(_ request: Int, for videoId: String) {
        if newest[videoId] == request { newest[videoId] = nil }
    }
}

/// The trailing ellipsis of a row or a card: opens `ItemMenu`.
public struct ItemMoreButton: View {
    private let item: MusicItem
    private let likeOverride: Binding<LikeStatus?>?
    private let isReachable: Bool
    /// Stays once made: the row counts as left while its menu is open, and the menu must not go with it.
    @State private var isMade = false

    /// - Parameter isReachable: False on the Mac until the pointer comes over the row: only the glyph is drawn till
    ///   then. The menu is a control of AppKit's own, and made for every row it was near half of what a row costs as it
    ///   scrolls into view. (The keyboard and VoiceOver have the row's context menu, which holds the same entries.)
    public init(_ item: MusicItem, likeOverride: Binding<LikeStatus?>? = nil, isReachable: Bool = true) {
        self.item = item
        self.likeOverride = likeOverride
        self.isReachable = isReachable
    }

    public var body: some View {
        if isReachable || isMade {
            Menu {
                ItemMenu(item, likeOverride: likeOverride)
            } label: {
                glyph(size: 17)
            }
            .accessibilityLabel("More actions for \(item.title)")
            .onAppear { isMade = true }
        } else {
            // As AppKit draws the menu's own: at its size, place and colour, whatever the label asks for.
            glyph(size: 13, color: BoomColor.textPrimary)
                .offset(x: 4)
                .accessibilityHidden(true)
        }
    }

    private func glyph(size: CGFloat, color: Color = BoomColor.textSecondary) -> some View {
        Image(systemName: "ellipsis")
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: BoomMetrics.minimumTarget, height: BoomMetrics.minimumTarget)
            .contentShape(Rectangle())
    }
}

extension View {
    /// Long press shows `ItemMenu` for the item.
    public func itemContextMenu(_ item: MusicItem, likeOverride: Binding<LikeStatus?>? = nil) -> some View {
        contextMenu {
            ItemMenu(item, likeOverride: likeOverride)
        }
    }
}
