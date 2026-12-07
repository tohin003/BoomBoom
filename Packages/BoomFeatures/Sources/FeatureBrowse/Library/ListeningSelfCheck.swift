import BoomModels
import BoomPlayer
import Foundation

/// Checks of what the listening puts on screen: the two shelves, the Top 100 lines and what removing does.
/// Run by `LibrarySelfCheck`.
enum ListeningSelfCheck {
    @MainActor
    static func run(api: any MusicAPI) async -> [String] {
        var report: [String] = []
        func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
            report.append((condition ? "PASS " : "FAIL ") + name + (condition ? "" : " (\(detail()))"))
        }
        var songs: [Song] = []
        for id in ["MPREb_afterhoursatlas", "MPREb_kodachromeweather", "MPREb_smallhours", "MPREb_tinroofpsalms", "MPREb_fieldnotesforlovers"] {
            songs += (try? await api.album(id: id).tracks) ?? []
        }
        guard songs.count >= 30 else {
            return ["FAIL top 100: the preview has songs to count (\(songs.count))"]
        }

        // Stores of their own, apart from the previews' settings.
        let suite = "selfcheck.listening"
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let downloads = DownloadStore(backend: nil, defaults: defaults)
        let listening = ListeningStore(downloads: downloads, defaults: defaults)

        // 1. Nothing counted: no shelves, and the row invites listening.
        check("recently played: hidden when nothing is counted", ListeningShelves.recentlyPlayed(listening.listens) == nil)
        check("most listened: hidden when nothing is counted", ListeningShelves.mostListened(listening.top) == nil)
        check("top 100 row: says it fills up as you listen",
              TopProgress.of(listening.top, store: downloads).rowLine(keeps: true) == "Fills up as you listen")

        // 2. Thirty songs, each played once, the last one newest: the shelf is the 20 newest, newest first.
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        for (index, song) in songs.prefix(30).enumerated() {
            listening.record(song, at: start.addingTimeInterval(Double(index)))
        }
        let recent = ListeningShelves.recentlyPlayed(listening.listens)
        let recentIDs = recent?.items.compactMap(\.song?.videoId) ?? []
        check("recently played: the 20 newest, newest first",
              recentIDs == songs.prefix(30).reversed().prefix(20).map(\.videoId), "\(recentIDs.count) songs")
        check("recently played: a shelf of cards with its own title",
              recent?.title == "Recently played" && recent?.layout == .carousel)

        // 3. Plays decide the top list; the shelf is its first ten, and ties go to the newest.
        for _ in 0..<5 { listening.record(songs[3], at: start.addingTimeInterval(100)) }
        for _ in 0..<2 { listening.record(songs[7], at: start.addingTimeInterval(101)) }
        let top = listening.top
        check("top: most played first", top.first?.id == songs[3].videoId && top.dropFirst().first?.id == songs[7].videoId,
              "\(top.prefix(2).map(\.plays))")
        let most = ListeningShelves.mostListened(top)
        check("most listened: the first ten of the top list, in order",
              most?.items.compactMap(\.song?.videoId) == top.prefix(10).map(\.song.videoId))
        check("recently played: a replayed song moves to the front",
              ListeningShelves.recentlyPlayed(listening.listens)?.items.first?.song?.videoId == songs[7].videoId)

        // 4. The lines.
        check("top 100 row: how many are on the phone",
              TopProgress(downloaded: 87, total: 100, bytes: 0).rowLine(keeps: true) == "87 of 100 on this phone")
        check("top 100 row: not kept on the phone",
              TopProgress(downloaded: 0, total: 100, bytes: 0).rowLine(keeps: false) == "100 songs · not kept on this phone")
        check("top 100 screen: nothing to report when empty",
              TopProgress(downloaded: 0, total: 0, bytes: 0).progressLine(keeps: true) == nil)
        check("top 100 screen: not kept",
              TopProgress(downloaded: 0, total: 30, bytes: 0).progressLine(keeps: false) == "Not kept on this phone")
        check("top 100 screen: progress with the size",
              TopProgress(downloaded: 87, total: 100, bytes: 412_000_000).progressLine(keeps: true)?
                  .hasPrefix("87 of 100 downloaded · ") == true)
        check("plays: one and many", TopSongsText.plays(1) == "1 play" && TopSongsText.plays(12) == "12 plays")

        // 5. The preview's downloads finish at once: the progress counts the top songs that are on the phone.
        let progress = TopProgress.of(listening.top, store: downloads)
        check("top 100: every song of the list is kept, and counted",
              progress.total == 30 && progress.downloaded == 30 && progress.bytes > 0, "\(progress)")
        check("top 100: kept as one collection of its own id",
              downloads.collections.contains { $0.id == ListeningStore.topCollectionID })

        // 6. Removing a song from the list keeps it out, and off the phone: playing it again does not bring it back.
        let out = songs[9]
        listening.keepOut(out.videoId)
        check("remove from top 100: gone from the list", !listening.top.contains { $0.id == out.videoId })
        check("remove from top 100: gone from the phone too", downloads.state(of: out.videoId) == nil)
        listening.record(out, at: start.addingTimeInterval(200))
        check("remove from top 100: playing it again leaves it out",
              !listening.top.contains { $0.id == out.videoId } && downloads.state(of: out.videoId) == nil)

        // 7. Removing the top list from Downloads switches keeping off instead: a play does not bring it back.
        let base = AppServices.preview(api: api)
        let services = AppServices(
            api: api, player: base.player, equalizer: base.equalizer, session: base.session, cache: base.cache,
            downloads: downloads, listening: listening)
        let own = DownloadCollection(id: "PLsomething", kind: .playlist, title: "Something")
        downloads.download(Array(songs.suffix(3)), as: own)
        services.removeDownloadedCollection("PLsomething")
        check("downloads: a real playlist is removed as before", !downloads.collections.contains { $0.id == "PLsomething" })
        services.removeDownloadedCollection(ListeningStore.topCollectionID)
        check("downloads: removing the top list switches keeping off",
              !listening.keepsTopDownloaded && !downloads.collections.contains { $0.id == ListeningStore.topCollectionID })
        listening.record(songs[3], at: start.addingTimeInterval(300))
        check("downloads: a play does not bring the top list back",
              !downloads.collections.contains { $0.id == ListeningStore.topCollectionID })
        check("downloads: the list itself is still there", !listening.top.isEmpty)
        return report
    }
}
