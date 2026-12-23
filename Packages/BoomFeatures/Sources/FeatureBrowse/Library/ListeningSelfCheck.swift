import BoomDesign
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
        listening.keepsTopDownloaded = true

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
              TopProgress(downloaded: 87, total: 100, bytes: 0).rowLine(keeps: true)
                  == "87 of 100 on this \(DeviceText.device)")
        check("top 100 row: not kept on the phone",
              TopProgress(downloaded: 0, total: 100, bytes: 0).rowLine(keeps: false)
                  == "100 songs · not kept on this \(DeviceText.device)")
        check("top 100 screen: nothing to report when empty",
              TopProgress(downloaded: 0, total: 0, bytes: 0).progressLine(keeps: true) == nil)
        check("top 100 screen: not kept",
              TopProgress(downloaded: 0, total: 30, bytes: 0).progressLine(keeps: false)
                  == "Not kept on this \(DeviceText.device)")
        check("top 100 screen: progress with the size",
              TopProgress(downloaded: 87, total: 100, bytes: 412_000_000).progressLine(keeps: true)?
                  .hasPrefix("87 of 100 downloaded · ") == true)
        check("plays: one and many", TopSongsText.plays(1) == "1 play" && TopSongsText.plays(12) == "12 plays")

        // The words under the list, and the account's own copy of it kept out of the library.
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        func footer(_ sharing: TopSharing.Status?, keeps: Bool = true, leavesOutBengali: Bool = false) -> String {
            TopSongsText.footer(keeps: keeps, leavesOutBengali: leavesOutBengali, sharing: sharing, now: now)
        }
        let plain = footer(nil)
        check("top 100 footer: says it is kept only while it is",
              plain.contains("kept on this") && !footer(nil, keeps: false).contains("kept on this"))
        check("top 100 footer: speaks of Bengali songs only where they stay out",
              !plain.contains("Bengali") && footer(nil, leavesOutBengali: true).contains("Bengali songs and songs you remove"))
        let shared = footer(.shared(devices: 2, checked: now.addingTimeInterval(-300)))
        check("top 100 footer: how the sharing stands",
              shared.contains("private playlist in your YouTube Music account")
                  && shared.hasSuffix("Shared by 2 devices, last checked 5 minutes ago."), shared)
        check("top 100 footer: nothing more when it is off", footer(.off) == plain)
        check("top 100 footer: signed out, only that signing in shares it",
              footer(.signedOut) == plain + " Sign in to share it with your other devices.")
        let library = LibraryContent(items: ["PL1", "PL2"].map { .playlist(PlaylistItem(id: $0, title: "My Top 100")) })
        check("library: the playlist the top 100 is kept in is left out",
              library.hiding(["PL2"]).items.map(\.id) == ["playlist:PL1"] && library.hiding([]) == library)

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
        let others = DownloadCollection(id: ListeningStore.topCollectionID + ".other", kind: .playlist, title: "My Top 100")
        downloads.download(Array(songs.suffix(3)), as: others)
        check("downloads: another account's top list is never asked for from the service",
              DownloadedCollectionScreen.source(for: others).endpoint == nil
                  && DownloadedCollectionScreen.source(for: own).endpoint != nil)
        services.removeDownloadedCollection(others.id)
        check("downloads: removing another account's top list leaves this one's",
              listening.keepsTopDownloaded && downloads.collections.map(\.id) == [ListeningStore.topCollectionID])
        services.removeDownloadedCollection(ListeningStore.topCollectionID)
        check("downloads: removing the top list switches keeping off",
              !listening.keepsTopDownloaded && !downloads.collections.contains { $0.id == ListeningStore.topCollectionID })
        listening.record(songs[3], at: start.addingTimeInterval(300))
        check("downloads: a play does not bring the top list back",
              !downloads.collections.contains { $0.id == ListeningStore.topCollectionID })
        check("downloads: the list itself is still there", !listening.top.isEmpty)

        // 8. The Mac Home's Top picks: the listener's own card, then each shelf's lead in the service's order.
        func shelf(_ id: String, _ items: [MusicItem], layout: Shelf.Layout = .carousel) -> Shelf {
            Shelf(id: id, title: "Shelf \(id)", layout: layout, items: items)
        }
        let feed = (0..<5).map { index in shelf("\(index)", songs[(index * 3)..<(index * 3 + 3)].map(MusicItem.song)) }
        let leads = feed.compactMap(\.items.first)
        let picks = TopPicks.choose(feed: feed, top: listening.top)
        check("top picks: the listener's card comes first",
              picks.first?.content == .mostPlayed(listening.top.prefix(4).map(\.song))
                  && picks.first?.caption == TopPicks.mostPlayedCaption)
        check("top picks: each shelf's lead, in the service's order",
              picks.dropFirst().map(\.content) == leads.map(TopPick.Content.item), "\(picks.map(\.caption))")
        check("top picks: captioned with the shelf's own title",
              picks.dropFirst().map(\.caption) == feed.map(\.title))
        let noPlays = TopPicks.choose(feed: feed, top: [])
        check("top picks: no plays, no card of the listener's",
              noPlays.map(\.content) == leads.map(TopPick.Content.item))
        check("top picks: an empty feed leaves the listener's card alone",
              TopPicks.choose(feed: [], top: listening.top).map(\.id) == [TopPicks.mostPlayedID])
        check("top picks: nothing at all when both are empty", TopPicks.choose(feed: [], top: []).isEmpty)

        // A shelf whose lead is already in the row gives its next item; one with nothing new gives none.
        let repeated = [
            shelf("a", [.song(songs[0]), .song(songs[1])]),
            shelf("b", [.song(songs[0]), .song(songs[2])]),
            shelf("c", [.song(songs[0])]),
            shelf("d", [.song(songs[3])]),
        ]
        let picked = TopPicks.choose(feed: repeated, top: []).compactMap { pick -> String? in
            if case .item(let item) = pick.content { item.song?.videoId } else { nil }
        }
        check("top picks: no card twice", picked == [songs[0], songs[2], songs[3]].map(\.videoId), "\(picked)")
        check("top picks: no card twice, by id", Set(picked).count == picked.count)

        // Text and top-result shelves are not recommendations; songs that cannot be played are passed over.
        var gone = songs[5]
        gone.isAvailable = false
        let mixed = [
            shelf("text", [.song(songs[4])], layout: .text),
            shelf("top", [.song(songs[4])], layout: .topResult),
            shelf("gone", [.song(gone), .song(songs[6])]),
        ]
        check("top picks: only playable items of recommendation shelves",
              TopPicks.choose(feed: mixed, top: []).map(\.content) == [.item(.song(songs[6]))])

        let many = (0..<12).map { index in shelf("m\(index)", [.song(songs[index])]) }
        check("top picks: at most eight with the listener's card",
              TopPicks.choose(feed: many, top: listening.top).count == TopPicks.limit)
        check("top picks: at most eight from the service alone",
              TopPicks.choose(feed: many, top: []).map(\.content) == many.prefix(TopPicks.limit).compactMap(\.items.first).map(TopPick.Content.item))

        // A mood chip: Home's Top picks come from the feed on screen only, never from the one it replaced.
        func picksOnScreen(_ home: HomeModel) -> [TopPick] {
            TopPicks.choose(feed: home.state.value?.content ?? [], top: [])
        }
        func loaded(_ home: HomeModel) async {
            for _ in 0..<150 where !home.state.isLoaded { try? await Task.sleep(for: .milliseconds(20)) }
        }
        let home = HomeModel()
        home.sync(revision: 0, api: api)
        await loaded(home)
        let before = picksOnScreen(home)
        if let chip = home.chips.dropFirst().first {
            let chipShelf = "\(chip.title) favourites"
            home.select(chip, api: api)
            check("top picks: none of the old feed's cards while a chip's feed loads",
                  !before.isEmpty && picksOnScreen(home).isEmpty, "\(before.count) then \(picksOnScreen(home).count)")
            await loaded(home)
            let after = picksOnScreen(home)
            check("top picks: the chip's own shelves once it arrives",
                  after.contains { $0.caption == chipShelf } && !before.contains { $0.caption == chipShelf },
                  "\(after.map(\.caption))")
        } else {
            check("top picks: the preview's Home has chips", false)
        }
        return report
    }
}
