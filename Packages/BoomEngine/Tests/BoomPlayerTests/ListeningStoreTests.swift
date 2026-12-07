import BoomModels
import Foundation
import Testing
@testable import BoomPlayer

private func song(_ id: String, title: String? = nil, artist: String? = nil, kind: Song.Kind = .song,
                  available: Bool = true) -> Song {
    Song(videoId: id, title: title ?? "Song \(id)", artists: artist.map { [ArtistRef(name: $0)] } ?? [], kind: kind,
         isAvailable: available)
}

private func freshDefaults() -> UserDefaults {
    UserDefaults(suiteName: "boom.tests.\(UUID().uuidString)")!
}

private let start = Date(timeIntervalSince1970: 1_800_000_000)

@MainActor
@Suite struct ListeningStoreTests {
    /// Downloads with nothing behind them: songs "arrive" at once, so what is on the phone is `items`.
    private func makeStores(defaults: UserDefaults = freshDefaults(), file: URL? = nil) -> (ListeningStore, DownloadStore) {
        let downloads = DownloadStore(backend: nil, defaults: defaults)
        return (ListeningStore(downloads: downloads, fileURL: file, defaults: defaults), downloads)
    }

    private func onPhone(_ downloads: DownloadStore) -> Set<String> { Set(downloads.items.map(\.id)) }

    @Test func rankingIsMostPlayedThenMostRecent() {
        let listens = [
            Listen(song: song("a"), plays: 2, lastPlayed: start),
            Listen(song: song("b"), plays: 5, lastPlayed: start),
            Listen(song: song("c"), plays: 2, lastPlayed: start.addingTimeInterval(60)),
            Listen(song: song("d", available: false), plays: 9, lastPlayed: start),
        ]
        let top = ListeningStore.ranked(listens, keptOut: [], standalone: [])
        #expect(top.map(\.id) == ["b", "c", "a"])
    }

    @Test func theTopListHoldsAtMostAHundred() {
        let listens = (0..<150).map { Listen(song: song("s\($0)"), plays: $0, lastPlayed: start) }
        let top = ListeningStore.ranked(listens, keptOut: [], standalone: [])
        #expect(top.count == ListeningStore.topLimit)
        #expect(top.first?.id == "s149" && top.last?.id == "s50")
    }

    @Test func playsAreCountedAndTheTopIsKeptOnThePhone() {
        let (store, downloads) = makeStores()
        store.record(song("a"), at: start)
        store.record(song("b"), at: start.addingTimeInterval(1))
        store.record(song("a"), at: start.addingTimeInterval(2))
        store.record(song("ep", kind: .episode), at: start.addingTimeInterval(3))
        #expect(store.listens.map(\.id) == ["a", "b"])
        #expect(store.listens.map(\.plays) == [2, 1])
        #expect(store.top.map(\.id) == ["a", "b"])
        let kept = downloads.collections.first { $0.id == ListeningStore.topCollectionID }
        #expect(kept?.songIDs == ["a", "b"] && kept?.kind == .playlist && kept?.title == "My Top 100")
        #expect(downloads.state(of: "a") == .downloaded)
    }

    /// 100 songs played once, then a new one played twice: the oldest of the once-played falls out.
    private func pushOut(_ store: ListeningStore) {
        for index in 0..<100 { store.record(song("s\(index)"), at: start.addingTimeInterval(Double(index))) }
        store.record(song("new"), at: start.addingTimeInterval(200))
        store.record(song("new"), at: start.addingTimeInterval(201))
    }

    @Test func aSongPushedOutOfTheTopComesOffThePhone() {
        let (store, downloads) = makeStores()
        pushOut(store)
        #expect(store.top.count == 100 && store.top.first?.id == "new")
        #expect(!store.top.contains { $0.id == "s0" })
        #expect(!onPhone(downloads).contains("s0") && onPhone(downloads).contains("s1"))
        #expect(downloads.songs(of: ListeningStore.topCollectionID).count == 100)
    }

    @Test func aSongPushedOutStaysWhenKeptOnItsOwn() {
        let (store, downloads) = makeStores()
        downloads.download(song("s0"))
        pushOut(store)
        #expect(!store.top.contains { $0.id == "s0" })
        #expect(onPhone(downloads).contains("s0"))
    }

    @Test func aSongPushedOutStaysWhenAnotherCollectionHoldsIt() {
        let (store, downloads) = makeStores()
        downloads.download([song("s0"), song("x")], as: DownloadCollection(id: "VLPL1", kind: .playlist, title: "Mine"))
        pushOut(store)
        #expect(onPhone(downloads).contains("s0"))
        #expect(downloads.collections.first { $0.id == "VLPL1" }?.songIDs == ["s0", "x"])
    }

    @Test func aBengaliSongStaysOutUntilDownloadedByTheListener() {
        let (store, downloads) = makeStores()
        let bengali = song("bn", title: "আমার সোনার বাংলা")
        for second in 0..<5 { store.record(bengali, at: start.addingTimeInterval(Double(second))) }
        store.record(song("en"), at: start.addingTimeInterval(10))
        #expect(store.listens.count == 2)
        #expect(store.top.map(\.id) == ["en"] && !onPhone(downloads).contains("bn"))
        downloads.download(bengali)
        #expect(store.top.map(\.id) == ["bn", "en"])
        // The next time the top list is kept, the song joins it.
        store.record(song("en"), at: start.addingTimeInterval(11))
        #expect(downloads.songs(of: ListeningStore.topCollectionID).map(\.id) == ["bn", "en"])
    }

    @Test func whatLooksBengali() {
        #expect(ListeningStore.isBengali(song("1", title: "তুমি")))
        #expect(ListeningStore.isBengali(song("2", title: "Hits", artist: "অর্ণব")))
        #expect(ListeningStore.isBengali(song("3", title: "Best BANGLA songs")))
        #expect(ListeningStore.isBengali(song("4", title: "Old (Bengali)")))
        var onAlbum = song("5")
        onAlbum.album = AlbumRef(name: "Bangla Rock")
        #expect(ListeningStore.isBengali(onAlbum))
        #expect(!ListeningStore.isBengali(song("6", title: "Bangladesh")))
        #expect(!ListeningStore.isBengali(song("7", title: "Bonfire", artist: "Bengalis")))
        #expect(!ListeningStore.isBengali(song("8", title: "Tum Hi Ho", artist: "Arijit Singh")))
    }

    @Test func aSongKeptOutLeavesTheTopAndThePhone() {
        let (store, downloads) = makeStores()
        store.record(song("a"), at: start)
        store.record(song("b"), at: start.addingTimeInterval(1))
        store.keepOut("a")
        #expect(store.top.map(\.id) == ["b"] && store.keptOut == ["a"])
        #expect(!onPhone(downloads).contains("a"))
        #expect(store.listens.map(\.id) == ["b", "a"])     // still counted, still "recently played"
        // Downloaded by the listener, it is let back in.
        downloads.download(song("a"))
        #expect(store.top.map(\.id) == ["b", "a"])
    }

    @Test func seedingFillsOnlyAnEmptyStoreAndSkipsEpisodes() {
        let (store, downloads) = makeStores()
        store.seed([song("x"), song("ep", kind: .episode), song("y"), song("x"), song("z")], now: start)
        #expect(store.listens.map(\.id) == ["x", "y", "z"] && store.listens.allSatisfy { $0.plays == 1 })
        #expect(store.top.map(\.id) == ["x", "y", "z"])
        #expect(downloads.songs(of: ListeningStore.topCollectionID).map(\.id) == ["x", "y", "z"])
        store.seed([song("w")], now: start)
        #expect(store.listens.map(\.id) == ["x", "y", "z"])

        let (counted, _) = makeStores()
        counted.record(song("a"), at: start)
        counted.seed([song("w")], now: start)
        #expect(counted.listens.map(\.id) == ["a"])
    }

    @Test func theStoreReadsBackWhatItWrote() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "boom-listening-\(UUID().uuidString)/l.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let (first, _) = makeStores(file: file)
        first.record(song("a"), at: start)
        first.record(song("a"), at: start.addingTimeInterval(1))
        first.record(song("b"), at: start.addingTimeInterval(2))
        first.keepOut("b")

        let (second, downloads) = makeStores(file: file)
        #expect(second.listens == first.listens && second.keptOut == ["b"])
        #expect(downloads.songs(of: ListeningStore.topCollectionID).map(\.id) == ["a"])

        try Data("not json".utf8).write(to: file)
        let (third, _) = makeStores(file: file)
        #expect(third.listens.isEmpty && third.keptOut.isEmpty)
    }

    @Test func lostCountsLeaveTheKeptSongsOnThePhone() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "boom-listening-\(UUID().uuidString)/l.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let defaults = freshDefaults()
        let (first, downloads) = makeStores(defaults: defaults, file: file)
        first.record(song("a"), at: start)
        first.record(song("b"), at: start.addingTimeInterval(1))

        try Data("not json".utf8).write(to: file)
        let restarted = ListeningStore(downloads: downloads, fileURL: file, defaults: defaults)
        #expect(restarted.listens.isEmpty)
        #expect(downloads.songs(of: ListeningStore.topCollectionID).map(\.id) == ["b", "a"])
        #expect(onPhone(downloads) == ["a", "b"])
    }

    @Test func turningKeepingOffRemovesTheListAndLeavesSongsKeptOnTheirOwn() {
        let defaults = freshDefaults()
        let (store, downloads) = makeStores(defaults: defaults)
        #expect(store.keepsTopDownloaded)
        downloads.download(song("b"))
        store.record(song("a"), at: start)
        store.record(song("b"), at: start.addingTimeInterval(1))
        store.keepsTopDownloaded = false
        #expect(!downloads.collections.contains { $0.id == ListeningStore.topCollectionID })
        #expect(onPhone(downloads) == ["b"])
        #expect(!ListeningStore(downloads: downloads, defaults: defaults).keepsTopDownloaded)
        store.keepsTopDownloaded = true
        #expect(downloads.songs(of: ListeningStore.topCollectionID).map(\.id) == ["b", "a"])
    }

    @Test func mobileDataIsTurnedOnOnceOnly() {
        let defaults = freshDefaults()
        let (_, downloads) = makeStores(defaults: defaults)
        #expect(downloads.isMobileDataAllowed)
        downloads.isMobileDataAllowed = false
        let (_, later) = makeStores(defaults: defaults)
        #expect(!later.isMobileDataAllowed)
    }

    @Test func theCountsStayBounded() {
        let (store, _) = makeStores()
        store.keepsTopDownloaded = false
        store.record(song("loved"), at: start)
        store.record(song("loved"), at: start)
        for index in 0..<2000 { store.record(song("o\(index)"), at: start.addingTimeInterval(Double(index + 1))) }
        #expect(store.listens.count == 2000)
        #expect(store.listens.contains { $0.id == "loved" })
        #expect(!store.listens.contains { $0.id == "o0" } && store.listens.first?.id == "o1999")
    }
}
