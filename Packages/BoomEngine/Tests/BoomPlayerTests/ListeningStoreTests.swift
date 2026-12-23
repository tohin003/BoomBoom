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
    MemoryDefaults()
}

private let start = Date(timeIntervalSince1970: 1_800_000_000)

@MainActor
@Suite struct ListeningStoreTests {
    /// Downloads with nothing behind them: songs "arrive" at once, so what is on the phone is `items`.
    /// With the owner's defaults, as most of these tests are about the songs kept on the phone.
    private func makeStores(
        defaults: UserDefaults = freshDefaults(), file: URL? = nil, ownerDefaults: Bool = true
    ) -> (ListeningStore, DownloadStore) {
        let downloads = DownloadStore(backend: nil, defaults: defaults)
        return (
            ListeningStore(downloads: downloads, fileURL: file, defaults: defaults, ownerDefaults: ownerDefaults), downloads)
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

    @Test func keepingOutTheOnlyTopSongTakesItOffThePhone() {
        let (store, downloads) = makeStores()
        store.record(song("a"), at: start)
        #expect(onPhone(downloads) == ["a"])
        store.keepOut("a")
        #expect(onPhone(downloads).isEmpty)
        #expect(downloads.songs(of: ListeningStore.topCollectionID).isEmpty)
    }

    @Test func withKeepingOffARemovedDownloadStaysInTheTopList() {
        let (store, downloads) = makeStores()
        store.keepsTopDownloaded = false
        downloads.download(song("a"))
        store.record(song("a"), at: start)
        store.removeDownloads(["a"])
        #expect(onPhone(downloads).isEmpty && store.keptOut.isEmpty && store.top.map(\.id) == ["a"])
    }

    @Test func removingATopSongsDownloadKeepsItOffThePhone() {
        let (store, downloads) = makeStores()
        downloads.download(song("own"))
        store.record(song("a"), at: start)
        store.record(song("own"), at: start.addingTimeInterval(1))
        downloads.download(song("x"))
        store.removeDownloads(["a", "own", "x"])
        #expect(onPhone(downloads).isEmpty)
        // The next counted plays bring none of them back.
        store.record(song("a"), at: start.addingTimeInterval(2))
        store.record(song("own"), at: start.addingTimeInterval(3))
        store.record(song("b"), at: start.addingTimeInterval(4))
        #expect(onPhone(downloads) == ["b"])
        // Only songs the top list held are kept out of it.
        #expect(store.keptOut == ["a", "own"])
        // Downloaded by the listener again, a song is let back in.
        downloads.download(song("a"))
        #expect(store.top.contains { $0.id == "a" })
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

    /// The top list keeps four songs, then the counts file becomes unreadable: the store that starts next.
    private func restartedWithLostCounts(_ file: URL) throws -> (ListeningStore, DownloadStore) {
        let defaults = freshDefaults()
        let (first, downloads) = makeStores(defaults: defaults, file: file)
        first.record(song("a"), at: start)
        for (index, id) in ["a", "b", "c", "d"].enumerated() {
            first.record(song(id), at: start.addingTimeInterval(Double(index + 1)))
        }
        #expect(downloads.songs(of: ListeningStore.topCollectionID).map(\.id) == lostKept)
        try Data("not json".utf8).write(to: file)
        return (ListeningStore(downloads: downloads, fileURL: file, defaults: defaults), downloads)
    }

    private let lostKept = ["a", "d", "c", "b"]

    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "boom-listening-\(UUID().uuidString)/l.json")
    }

    @Test func lostCountsLeaveTheKeptSongsOnThePhone() throws {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let (restarted, downloads) = try restartedWithLostCounts(file)
        // Counted again from what the top list keeps: falling from the first song, the last with 2 plays.
        #expect(restarted.listens.map(\.id) == lostKept && restarted.listens.map(\.plays) == [5, 4, 3, 2])
        #expect(downloads.songs(of: ListeningStore.topCollectionID).map(\.id) == lostKept)
        #expect(onPhone(downloads) == Set(lostKept))
    }

    @Test func aPlayAfterLostCountsTakesNoKeptSongOffThePhone() throws {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let (restarted, downloads) = try restartedWithLostCounts(file)
        restarted.record(song("new"), at: start.addingTimeInterval(100))
        #expect(onPhone(downloads) == Set(lostKept + ["new"]))
        #expect(restarted.listens.first { $0.id == "new" }?.plays == 1)
        #expect(Set(downloads.songs(of: ListeningStore.topCollectionID).map(\.id)) == Set(lostKept + ["new"]))
    }

    @Test func aFirstPlayAfterLostCountsOnAFullListTakesNoKeptSongOffThePhone() throws {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let defaults = freshDefaults()
        let (first, downloads) = makeStores(defaults: defaults, file: file)
        for index in 0..<100 { first.record(song("s\(index)"), at: start.addingTimeInterval(Double(index))) }
        let kept = downloads.songs(of: ListeningStore.topCollectionID).map(\.id)
        #expect(kept.count == 100)
        try Data("not json".utf8).write(to: file)
        let restarted = ListeningStore(downloads: downloads, fileURL: file, defaults: defaults)
        restarted.record(song("new"), at: start.addingTimeInterval(200))
        #expect(onPhone(downloads) == Set(kept))
        #expect(restarted.listens.first { $0.id == "new" }?.plays == 1)
        // The ordinary rule is back: a second play ties the last kept song's two plays and wins on recency.
        restarted.record(song("new"), at: start.addingTimeInterval(201))
        #expect(onPhone(downloads) == Set(kept.dropLast() + ["new"]))
    }

    @Test func theFirstDaySeedAfterLostCountsTakesNoKeptSongOffThePhone() throws {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let (restarted, downloads) = try restartedWithLostCounts(file)
        restarted.seed([song("h1"), song("h2"), song("b")], now: start.addingTimeInterval(100))
        #expect(onPhone(downloads).isSuperset(of: lostKept))
        #expect(Set(downloads.songs(of: ListeningStore.topCollectionID).map(\.id)).isSuperset(of: lostKept))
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

    @Test func aNewInstallOfSomebodyElseKeepsNothingByItselfAndCountsEverySong() {
        let defaults = freshDefaults()
        let (store, downloads) = makeStores(defaults: defaults, ownerDefaults: false)
        store.record(song("bn", title: "আমার সোনার বাংলা"), at: start)
        #expect(!store.keepsTopDownloaded && store.sharesTop && !downloads.isMobileDataAllowed)
        #expect(store.top.map(\.id) == ["bn"] && downloads.items.isEmpty && downloads.collections.isEmpty)

        // Turned on by the listener it keeps the songs, over Wi-Fi only, and none of the owner's defaults come with it.
        store.keepsTopDownloaded = true
        #expect(onPhone(downloads) == ["bn"] && !downloads.isMobileDataAllowed)
        let later = ListeningStore(downloads: downloads, defaults: defaults)
        #expect(later.keepsTopDownloaded && later.sharesTop && !later.leavesOutBengali && !downloads.isMobileDataAllowed)
    }

    @Test func theOwnersNewInstallHasTheirDefaults() {
        let (store, downloads) = makeStores()
        #expect(store.keepsTopDownloaded && store.sharesTop && store.leavesOutBengali && downloads.isMobileDataAllowed)
    }

    @Test(arguments: [true, false]) func sharingIsOnUntilTurnedOffAndThatIsKept(ownerDefaults: Bool) {
        let defaults = freshDefaults()
        let (store, downloads) = makeStores(defaults: defaults, ownerDefaults: ownerDefaults)
        #expect(store.sharesTop)
        store.sharesTop = false
        let later = ListeningStore(downloads: downloads, defaults: defaults, ownerDefaults: ownerDefaults)
        #expect(!later.sharesTop)
    }

    /// An install from before version 1.1, which never wrote down that the top songs are kept.
    @Test(arguments: [true, false]) func anOlderInstallGoesOnAsItWas(mobileData: Bool) {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let defaults = freshDefaults()
        let (before, downloads) = makeStores(defaults: defaults, file: file)
        for index in 0..<100 { before.record(song("s\(index)"), at: start.addingTimeInterval(Double(index))) }
        for _ in 0..<3 { before.record(song("bn", title: "আমার সোনার বাংলা"), at: start.addingTimeInterval(200)) }
        downloads.isMobileDataAllowed = mobileData
        let kept = downloads.songs(of: ListeningStore.topCollectionID).map(\.id), settings = settings(defaults)
        #expect(kept.count == 100)

        let updated = ListeningStore(downloads: downloads, fileURL: file, defaults: defaults, ownerDefaults: false)
        #expect(settings == self.settings(defaults))
        #expect(updated.keepsTopDownloaded && updated.sharesTop && downloads.isMobileDataAllowed == mobileData)
        updated.record(song("s99"), at: start.addingTimeInterval(300))
        #expect(Set(downloads.songs(of: ListeningStore.topCollectionID).map(\.id)) == Set(kept))
    }

    private func settings(_ defaults: UserDefaults) -> [String: Bool?] {
        let keys = ["listening.keepsTopDownloaded", "listening.didAllowMobileData", "listening.sharesTop", "downloads.mobileData"]
        return Dictionary(uniqueKeysWithValues: keys.map { ($0, defaults.object(forKey: $0) as? Bool) })
    }

    @Test func aKeptListWithoutItsSettingsStaysOnThePhone() {
        let (first, downloads) = makeStores()
        first.record(song("a"), at: start)
        let other = ListeningStore(downloads: downloads, defaults: freshDefaults(), ownerDefaults: false)
        #expect(other.keepsTopDownloaded && onPhone(downloads) == ["a"])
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
