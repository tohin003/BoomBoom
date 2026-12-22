import BoomModels
import Foundation
import Testing
@testable import BoomPlayer

@MainActor
@Suite struct TopSharingTests {
    private let service = MadeUpService()
    private let clock = TestClock()

    private func device(_ account: String? = "google-1") -> Device { Device(service, clock, account: account) }

    /// Two devices with a×5, b×3 and b×4, c×2, after each has looked twice.
    private func pair() async -> (Device, Device) {
        let phone = device(), mac = device()
        phone.play("a", 5)
        phone.play("b", 3)
        mac.play("b", 4)
        mac.play("c", 2)
        for _ in 0..<2 {
            await phone.look()
            await mac.look()
        }
        return (phone, mac)
    }

    private func tracks(_ account: String = "google-1") -> [String] {
        (service.ours(account)?.playlist.tracks ?? []).map { $0.videoId.trimmingCharacters(in: ["-"]) }
    }

    private func change(_ change: (inout MadeUpService.Playlist) -> Void) throws {
        let ours = try #require(service.ours())
        var playlist = ours.playlist
        change(&playlist)
        service.accounts["google-1"]?[ours.id] = playlist
    }

    // MARK: 1 and 2

    @Test func a01_bothDevicesShowAndKeepTheSameList() async {
        let (phone, mac) = await pair()
        for device in [phone, mac] {
            #expect(device.list == ["b 7", "a 5", "c 2"])
            #expect(device.kept == ["b", "a", "c"])
            #expect(device.downloads.items.count == 3 && device.downloads.items.allSatisfy(\.isDownloaded))
            #expect(device.sharing.status == .shared(devices: 2, checked: device.store.shared.lookedAt ?? .distantPast))
        }
        #expect(Set(tracks()) == ["a", "b", "c"] && tracks().count == 3)
        // The titles of the other device's songs came along, without their place in the playlist.
        #expect(phone.store.top.last?.song.title == "Song c" && phone.store.top.last?.song.setVideoId == nil)
    }

    @Test func a01_theListStaysOfflineSignedOutAndAfterARestart() async {
        let (phone, _) = await pair()
        await phone.backend.signOut()
        phone.restart()
        #expect(phone.list == ["b 7", "a 5", "c 2"] && phone.kept == ["b", "a", "c"])
        #expect(phone.sharing.status == .signedOut)
        phone.play("c", 9)
        #expect(phone.list == ["c 11", "b 7", "a 5"])
    }

    @Test func a01_aDeviceThatPlayedNothingKeepsTheOthersListAfterARestart() async {
        let phone = device(), mac = device()
        phone.play("a", 5)
        await phone.look()
        await mac.look()
        #expect(mac.list == ["a 5"] && mac.kept == ["a"])
        mac.restart()
        // Its kept songs are the phone's, not lost counts of its own.
        #expect(mac.store.listens.isEmpty && mac.list == ["a 5"] && mac.kept == ["a"])
        await mac.look()
        await phone.look()
        #expect(phone.list == ["a 5"])
    }

    @Test func a02_lookingAgainWithoutAPlayWritesNothing() async {
        let (phone, mac) = await pair()
        service.writes = []
        for _ in 0..<5 {
            await phone.look()
            await mac.look()
            clock.pass(3600)
        }
        #expect(service.writes.isEmpty)
    }

    // MARK: 3

    @Test func a03_bothWriteAtTheSameTime() async throws {
        let (phone, mac) = await pair()
        phone.play("p", 3)
        mac.play("m", 4)
        // The Mac reads and writes in full between the phone's read and its write.
        service.beforeWrite = ("text", { await mac.look() })
        await phone.look()
        #expect(service.beforeWrite == nil)
        for device in [phone, mac] { #expect(Set(device.kept).isSuperset(of: ["a", "b", "c"])) }
        #expect(phone.kept.contains("p") && mac.kept.contains("m"))
        for _ in 0..<2 {
            await mac.look()
            await phone.look()
        }
        #expect(phone.list == ["b 7", "a 5", "m 4", "p 3", "c 2"] && mac.list == phone.list)
        #expect(SharedTopText.read(service.ours()?.playlist.description).count == 2)
        #expect(tracks().sorted() == ["a", "b", "c", "m", "p"])
        #expect(phone.store.shared.pausedUntil == nil && mac.store.shared.pausedUntil == nil)
    }

    @Test func a03_twoDevicesThatEachMadeAPlaylistFindOneList() async {
        let phone = device(), mac = device()
        phone.play("a", 5)
        mac.play("b", 4)
        service.beforeWrite = ("create", { await mac.look() })
        await phone.look()
        #expect(service.playlists().count == 2)
        for _ in 0..<3 {
            await phone.look()
            await mac.look()
        }
        #expect(phone.list == ["a 5", "b 4"] && mac.list == phone.list && service.playlists().count == 2)
        service.writes = []
        await phone.look()
        await mac.look()
        #expect(service.writes.isEmpty)
    }

    // MARK: 4

    enum Damage: CaseIterable { case cut, changedCharacter, emptied, spaces, deleted }

    @Test(arguments: Damage.allCases) func a04_damageInTheAccountCostsNothing(_ damage: Damage) async throws {
        let (phone, mac) = await pair()
        let before = (phone.state, mac.state)
        let id = try #require(service.ours()?.id)
        try change { playlist in
            switch damage {
            case .cut: playlist.description = String(playlist.description.dropLast(20))
            case .changedCharacter: playlist.description = playlist.description.replacingOccurrences(of: vid("b"), with: vid("x"))
            case .emptied: playlist.description = ""
            case .spaces: playlist.description = playlist.description.replacingOccurrences(of: "\n", with: "   ")
            case .deleted: break
            }
        }
        if damage == .deleted { service.accounts["google-1"]?[id] = nil }
        service.writes = []
        for _ in 0..<4 {
            await phone.look()
            #expect(phone.state == before.0)
            await mac.look()
            #expect(mac.state == before.1)
        }
        if damage == .spaces { #expect(service.writes.isEmpty) }
        // The account holds both records again, in one playlist of ours.
        #expect(SharedTopText.read(service.ours()?.playlist.description).count == 2)
        #expect(tracks().sorted() == ["a", "b", "c"])
        #expect(service.playlists().values.filter { SharedTopText.isOurs($0.description) }.count == 1)
        // Without its marker the first one is not ours to write to any more.
        if damage == .emptied { #expect(!service.writes.contains { $0.hasSuffix(id) }) }
        service.writes = []
        await phone.look()
        await mac.look()
        #expect(service.writes.isEmpty)
    }

    // MARK: 5

    @Test(arguments: [true, false]) func a05_theOwnersOwnPlaylistIsNeverWritten(isListed: Bool) async throws {
        service.accounts["google-1"] = ["PLa": .init(title: "My Top 100", description: "Mine", tracks: [service.track(vid("z"))])]
        service.listsNewPlaylists = isListed
        let phone = device()
        phone.play("a", 2)
        for _ in 0..<5 { await phone.look() }
        #expect(service.playlists().count == 2)
        let own = try #require(service.playlists()["PLa"])
        #expect(own.description == "Mine" && own.tracks.map(\.videoId) == [vid("z")])
        #expect(!service.writes.contains { $0.hasSuffix("PLa") })
        #expect(service.writes.filter { $0.contains("create") }.count == 1)
        #expect(phone.store.sharedPlaylists == ["PLnew1"])
        #expect(phone.list == ["a 2"])
    }

    @Test func a05_aPlaylistThatNeverShowsItsMarkerIsNotMadeAgain() async {
        service.keepsText = { _ in "" }
        let phone = device()
        phone.play("a", 2)
        for _ in 0..<10 {
            await phone.look()
            clock.pass(4 * 3600)
        }
        #expect(service.playlists().count == 1)
        #expect(phone.sharing.status == .failed(.notKept) && phone.list == ["a 2"])
    }

    // MARK: 6

    /// Every request of a look fails once, in each way; the look after it succeeds.
    @Test(arguments: [MusicAPIError.network("down"), .signedOut, .unauthorized])
    func a06_aFailureAtAnyRequestChangesNothingHere(_ error: MusicAPIError) async throws {
        var number = 0
        while number < 40 {
            let service = MadeUpService(), clock = TestClock()
            let phone = Device(service, clock), mac = Device(service, clock)
            phone.play("a", 5)
            await phone.look()
            phone.play("b", 6)
            phone.play("a2", 1)
            phone.store.keepOut(vid("a"))
            await mac.look()
            await phone.look()
            mac.play("c", 2)
            // There is news to read and to write; "a" is on its way out.
            // A second copy of a listed song makes the look end with a removal.
            let ours = try #require(service.ours())
            service.accounts["google-1"]?[ours.id]?.tracks.append(service.track(vid("b")))
            let before = mac.state
            #expect(before.list == ["a 5", "c 2"])
            service.requests = 0
            service.writes = []
            service.failing = (number, error)
            await mac.look()
            let didFail = service.requests > number
            if didFail, number <= 3 {
                #expect(mac.state == before, "request \(number)")
                #expect(mac.sharing.status == .failed(.unreachable))
            } else {
                // The text is written: the lists are exchanged, whatever happens to the songs.
                #expect(mac.list == ["b 6", "c 2", "a2 1"], "request \(number)")
                #expect(mac.sharing.status == .shared(devices: 2, checked: mac.store.shared.lookedAt ?? .distantPast))
            }
            service.failing = nil
            await mac.look(2)
            await phone.look(2)
            await mac.look()
            #expect(mac.list == ["b 6", "c 2", "a2 1"] && phone.list == mac.list && mac.kept == phone.kept, "request \(number)")
            #expect(service.playlists().count == 1)
            #expect(tracks(in: service).sorted() == ["a2", "b", "c"], "request \(number)")
            #expect(mac.sharing.status == .shared(devices: 2, checked: mac.store.shared.lookedAt ?? .distantPast))
            if !didFail { break }
            number += 1
        }
        // Two library pages, the playlist, the text, adding, removing.
        #expect(number == 6)
    }

    @Test func a06_aFailureWhileTheFirstPlaylistIsMade() async {
        for number in 0..<4 {
            let service = MadeUpService(), clock = TestClock()
            let phone = Device(service, clock)
            phone.play("a", 5)
            let before = phone.state
            service.failing = (number, .network("down"))
            await phone.look()
            #expect(phone.state == before)
            service.failing = nil
            await phone.look(2)
            #expect(service.playlists().count == 1 && tracks(in: service) == ["a"])
            #expect(service.writes.count == 2, "\(service.writes)")
        }
    }

    private func tracks(in service: MadeUpService) -> [String] {
        (service.ours()?.playlist.tracks ?? []).map { $0.videoId.trimmingCharacters(in: ["-"]) }
    }

    @Test func a06_signedOutOrSwitchedOffNothingIsAsked() async {
        let phone = device(nil)
        phone.play("a", 2)
        await phone.look()
        #expect(service.requests == 0 && phone.list == ["a 2"] && phone.sharing.status == .signedOut)
        let (one, two) = await pair()
        one.store.sharesTop = false
        #expect(one.list == ["a 5", "b 3"] && one.kept == ["a", "b"])
        service.requests = 0
        await one.look()
        #expect(service.requests == 0 && one.sharing.status == .off)
        one.restart()
        #expect(!one.store.sharesTop && one.list == ["a 5", "b 3"])
        one.store.sharesTop = true
        #expect(one.list == two.list && one.kept == two.kept)
    }

    // MARK: 7

    @Test func a07_aSongTakenOutOnOneDeviceIsGoneOnBoth() async {
        let (phone, mac) = await pair()
        phone.store.keepOut(vid("b"))
        #expect(phone.list == ["a 5", "c 2"] && phone.kept == ["a", "c"])
        await phone.look()
        await mac.look()
        #expect(mac.list == ["a 5", "c 2"] && mac.kept == ["a", "c"] && mac.downloads.state(of: vid("b")) == nil)
        #expect(tracks().sorted() == ["a", "c"])
        // Taken off a device that never played it, in the way the Downloads page does it.
        mac.store.removeDownloads([vid("a")])
        await mac.look()
        await phone.look()
        #expect(phone.list == ["c 2"] && phone.kept == ["c"] && mac.list == phone.list)
    }

    @Test func a07_aSongDownloadedByItselfStaysOnThisDevice() async {
        let (phone, mac) = await pair()
        mac.downloads.download(sharedSong("b"))
        phone.store.keepOut(vid("b"))
        for _ in 0..<2 {
            await phone.look()
            await mac.look()
        }
        #expect(phone.list == ["a 5", "c 2"])
        #expect(mac.list.contains("b 4") && mac.kept.contains("b") && mac.downloads.state(of: vid("b")) == .downloaded)
        // What this device lets in is its own affair: the account has the list of all.
        #expect(tracks().sorted() == ["a", "c"])
    }

    @Test func a07_aSongAnotherDeviceLetInIsIn() async {
        let phone = device(), mac = device()
        phone.play("bn", 3, title: "Best Bangla songs")
        phone.downloads.download(sharedSong("bn", title: "Best Bangla songs"))
        mac.play("bn", 2, title: "Best Bangla songs")
        #expect(mac.list.isEmpty)
        await phone.look()
        await mac.look()
        #expect(mac.list == ["bn 3"] && mac.kept == ["bn"])
    }

    @Test(arguments: [0, 10, 20, 40], [30, 60, 100])
    func a07_aSecondDeviceNeverShortensTheList(marks: Int, spread: Int) async throws {
        let phone = device(), mac = device()
        let listens = (0..<150).map { song in
            Listen(song: sharedSong("s\(song)"), plays: max(1, spread - song * spread / 100), lastPlayed: clock.now)
        }
        try phone.restart(with: OldSaved(listens: listens, keptOut: Set((0..<marks).map { vid("o\($0)") })))
        mac.play("m")
        for _ in 0..<2 {
            await phone.look()
            await mac.look()
        }
        #expect(phone.kept.count == 100)
    }

    @Test func a07_moreSongsTakenOutThanARecordHoldsStayOut() async {
        let phone = device(), mac = device()
        for index in 0..<60 { mac.play("s\(index)", 70 - index) }
        for _ in 0..<2 {
            await mac.look()
            await phone.look()
        }
        #expect(phone.kept.count == 60)
        let out = (0..<45).map { "s\($0)" }
        for name in out { phone.store.removeDownloads([vid(name)]) }
        for _ in 0..<2 {
            await phone.look()
            await mac.look()
        }
        #expect(Set(phone.kept).isDisjoint(with: out))
    }

    @Test func a07_theFirstLookThatSeesTheSongWritesTheMark() async {
        let phone = device(), mac = device()
        // The phone knows the account already, so what it remembers of the others is behind.
        phone.play("a")
        await phone.look()
        mac.play("b", 4)
        await mac.look()
        phone.store.keepOut(vid("b"))
        await phone.look()
        #expect(SharedTopText.read(service.ours()?.playlist.description).flatMap(\.out) == [vid("b")])
    }

    @Test func a07_aSongNobodyElseHasIsNotNamed() async {
        let (phone, mac) = await pair()
        phone.store.keepOut(vid("z"))
        await phone.look()
        await mac.look()
        #expect(service.ours()?.playlist.description.contains(vid("z")) == false)
    }

    // MARK: 8

    /// The file as the app wrote it before the list was shared.
    struct OldSaved: Codable, Equatable {
        var listens: [Listen]
        var keptOut: Set<String>
    }

    @Test func a08_filesOfBothVersionsAreRead() async throws {
        let (phone, _) = await pair()
        phone.store.keepOut(vid("z"))
        let new = try JSONDecoder().decode(OldSaved.self, from: Data(contentsOf: phone.file))
        #expect(new.listens == phone.store.listens && new.keptOut == [vid("z")])

        let old = OldSaved(listens: new.listens, keptOut: [vid("y")])
        try JSONEncoder().encode(old).write(to: phone.file)
        phone.restart()
        #expect(phone.store.listens == old.listens && phone.store.keptOut == old.keptOut)
        #expect(phone.list == ["a 5", "b 3"])
    }

    @Test func a08_aDamagedSharedPartNeverCostsTheCounts() async throws {
        let (phone, _) = await pair()
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: phone.file)) as? [String: Any])
        json["shared"] = ["device": 5]
        try JSONSerialization.data(withJSONObject: json).write(to: phone.file)
        let before = phone.store.listens
        phone.restart()
        #expect(phone.store.listens == before && !before.isEmpty)
    }

    // MARK: 9

    @Test func a09_theLargestListsFitAndAFourthDeviceSettles() async throws {
        let devices = (0..<4).map { _ in device() }
        func fill(_ index: Int) throws {
            // Every song with its own number of plays is the longest text there is.
            let listens = (0..<400).map { song in
                Listen(song: sharedSong("d\(index)s\(song)"), plays: max(1, 100 - song), lastPlayed: clock.now)
            }
            try devices[index].restart(with: OldSaved(listens: listens, keptOut: Set((300..<345).map { vid("d\(index)s\($0)") })))
        }
        for index in 0..<3 { try fill(index) }
        for _ in 0..<3 { for device in devices.prefix(3) { await device.look() } }
        #expect(SharedTopText.read(service.ours()?.playlist.description).count == 3)
        #expect((service.ours()?.playlist.description.count ?? .max) <= 5000)
        #expect(devices[0].list.count == 100 && devices[0].list == devices[1].list && devices[1].list == devices[2].list)
        #expect(tracks().count == 100 && Set(tracks()).count == 100)

        try fill(3)
        await devices[3].look()
        #expect((service.ours()?.playlist.description.count ?? .max) <= 5000)
        for _ in 0..<3 { for device in devices.prefix(3) { await device.look() } }
        service.writes = []
        for _ in 0..<4 { for device in devices.prefix(3) { await device.look() } }
        #expect(service.writes.isEmpty)
        #expect(devices[0].list == devices[1].list && devices[1].list == devices[2].list)
    }

    // MARK: 10

    @Test func a10_theAccountChangesInTheMiddleOfALook() async {
        for number in 0..<8 {
            let service = MadeUpService(), clock = TestClock()
            let phone = Device(service, clock), mac = Device(service, clock)
            mac.play("m", 3)
            await mac.look()
            await phone.look()
            phone.play("a", 5)
            // The listener switches while this request is on its way.
            let backend = phone.backend
            service.requests = 0
            service.onRequest = { asked in
                guard asked == number else { return }
                await MainActor.run { if backend.active == "default" { backend.signIn("google-2", profile: "p1") } }
            }
            await phone.look()
            service.onRequest = nil
            #expect(service.playlists("google-2").isEmpty, "request \(number)")
            #expect(!service.writes.contains { $0.hasPrefix("google-2") })
            guard phone.backend.active == "p1" else { continue }
            #expect(phone.sharing.status == .otherAccount)
            // Back in the first account, it goes on.
            phone.backend.switchProfile(to: "default")
            await phone.look()
            #expect(phone.list == ["a 5", "m 3"])
        }
    }

    @Test func a10_twoSignedInAccountsNeverGetEachOthersLists() async {
        let (phone, _) = await pair()
        let other = device("google-2")
        other.play("o", 9)
        await other.look()
        phone.backend.signIn("google-2", profile: "p1")
        service.writes = []
        let before = phone.state
        await phone.look(3)
        #expect(phone.state == before && service.writes.isEmpty && phone.sharing.status == .otherAccount)

        // The first account is signed out: the list moves, but not before the other account was read.
        await phone.backend.removeProfile("default")
        service.requests = 0
        service.failing = (0, .network("down"))
        await phone.look()
        #expect(phone.state == before && service.writes.isEmpty)
        service.failing = nil
        await phone.look()
        #expect(phone.list == ["o 9", "a 5", "b 3"])
        #expect(!tracks("google-2").contains("c"))
    }

    @Test func a10_anotherAccountInTheSameProfile() async {
        let (phone, _) = await pair()
        await phone.backend.signOut()
        await phone.look()
        #expect(phone.list == ["b 7", "a 5", "c 2"])
        phone.backend.signIn("google-3", profile: "default")
        await phone.look()
        #expect(phone.list == ["a 5", "b 3"])
        #expect(tracks("google-3").sorted() == ["a", "b"])
    }

    @Test func a10_anotherAccountInTheSameProfileDuringALook() async {
        let (phone, mac) = (device(), device())
        phone.play("a", 5)
        mac.play("m", 4)
        for _ in 0..<2 {
            await phone.look()
            await mac.look()
        }
        let backend = phone.backend, sharing = phone.sharing, number = service.requests
        service.onRequest = { asked in
            guard asked == number else { return }
            await backend.signOut()
            // What the app does at every change of account; the look that hangs is still running.
            await sharing.look()
            await backend.signIn("google-2", profile: "default")
        }
        await phone.look()
        service.onRequest = nil
        await phone.look(3)
        #expect(phone.list == ["a 5"])
        #expect(!tracks("google-2").contains("m"))
    }

    @Test func a10_aCopiedLibraryBecomesADeviceOfItsOwn() async {
        let phone = device()
        phone.play("a", 2)
        await phone.look()
        let copy = Device(service, clock, copyOf: phone)
        phone.play("a", 1)
        await phone.look()
        await copy.look()
        #expect(copy.store.shared.device != phone.store.shared.device)
        await phone.look()
        #expect(phone.list == ["a 5"] && copy.list == phone.list)
    }

    // MARK: 11

    @Test func a11_aRefusedSongIsLeftAndTheOthersAreAdded() async {
        service.refusedSongs = [vid("s7")]
        let phone = device()
        for index in 0..<30 { phone.play("s\(index)", 1) }
        await phone.look()
        #expect(tracks().count == 29 && !tracks().contains("s7"))
        service.writes = []
        service.requests = 0
        await phone.look()
        // The library's two pages and the playlist: no song is sent again.
        #expect(service.writes.isEmpty && service.requests == 3)
    }

    @Test func a11_neverMoreThanAHundredNorOneTwice() async {
        let phone = device(), mac = device()
        for index in 0..<130 { phone.play("p\(index)", 1) }
        for index in 0..<130 { mac.play("m\(index)", 1) }
        for round in 0..<10 {
            phone.play("p\(round * 9)", round + 1)
            mac.play("m\(round * 7)", round + 2)
            let device = round.isMultiple(of: 2) ? phone : mac
            await device.look()
        }
        #expect(tracks().count == 100 && Set(tracks()).count == 100)
        await phone.look()
        await mac.look()
        await phone.look()
        #expect(phone.list == mac.list && Set(tracks()) == Set(phone.list.map { String($0.split(separator: " ")[0]) }))
    }

    @Test func a11_aSongThatStandsTwiceIsTakenOutOnce() async throws {
        let (phone, _) = await pair()
        try change { $0.tracks.append(service.track(vid("a"))) }
        await phone.look()
        #expect(tracks().sorted() == ["a", "b", "c"])
    }

    // MARK: 12

    @Test func a12_thePlaylistIsPrivate() async {
        _ = await pair()
        #expect(service.playlists().count == 1 && service.ours()?.playlist.privacy == .private)
        #expect(service.ours()?.playlist.title == "My Top 100")
    }

    @Test func a12_aTextThatComesBackChangedCausesNoLoop() async {
        service.keepsText = { $0.replacingOccurrences(of: " ", with: "  ").trimmingCharacters(in: .whitespacesAndNewlines) + "\n " }
        let (phone, mac) = await pair()
        #expect(phone.list == ["b 7", "a 5", "c 2"] && mac.list == phone.list)
        service.writes = []
        await phone.look(3)
        await mac.look(3)
        #expect(service.writes.isEmpty)
    }

    @Test func a12_aTextThatIsCutStopsTheWriting() async {
        service.keepsText = { String($0.dropLast(5)) }
        let phone = device()
        phone.play("a", 2)
        await phone.look(6)
        // Made, written once more, then nothing for six hours.
        #expect(service.writes.filter { !$0.contains("add") }.count == 2, "\(service.writes)")
        #expect(phone.sharing.status == .failed(.notKept) && phone.list == ["a 2"])
        service.keepsText = { $0 }
        clock.pass(6 * 3600 + 60)
        await phone.look(2)
        #expect(phone.sharing.status == .shared(devices: 1, checked: phone.store.shared.lookedAt ?? .distantPast))
    }

    @Test func a13_aRenamedPlaylistDoesNotSplitTheDevices() async throws {
        let phone = device(), mac = device()
        phone.play("a", 5)
        await phone.look(2)
        let id = try #require(service.ours()?.id)
        service.accounts["google-1"]?[id]?.title = "Favourites"
        mac.play("b", 2)
        for _ in 0..<5 {
            await mac.look()
            await phone.look()
        }
        #expect(phone.list == ["a 5", "b 2"] && mac.list == phone.list)
    }

    @Test func a13_aPlaylistThatCannotBeOpenedDoesNotStopTheSharing() async {
        service.accounts["google-1"] = ["PLa": .init(title: "My Top 100", description: "")]
        service.refusedPlaylists = ["PLa"]
        let phone = device()
        phone.play("a")
        await phone.look(5)
        #expect(tracks() == ["a"] && phone.sharing.status == .shared(devices: 1, checked: phone.store.shared.lookedAt ?? .distantPast))
    }

    // MARK: 14, what the real service does

    @Test func a14_officialVideosDoNotHoldTheListsUp() async {
        let phone = device(), mac = device()
        let videos = (0..<14).map { "v\($0)" }
        for index in 0..<11 { service.otherIDs[vid("v\(index)")] = vid("w\(index)") }
        for name in videos { mac.play(name, 9) }
        for index in 0..<68 { mac.play("s\(index)", 3) }
        for index in 0..<120 { phone.play("p\(index)", 2) }
        for name in ["s0", "s1", "v0", "v12"] { phone.play(name, 1) }
        await mac.look()
        await phone.look()
        await mac.look()
        #expect(mac.list == phone.list && mac.list.count == 100)
        for device in [phone, mac] {
            #expect(device.sharing.status == .shared(devices: 2, checked: device.store.shared.lookedAt ?? .distantPast))
        }
        for _ in 0..<8 {
            await phone.look()
            await mac.look()
        }
        service.writes = []
        await phone.look()
        await mac.look()
        #expect(service.writes.isEmpty)
        #expect(Set(tracks()).count == tracks().count)
        let listed = Set(mac.list.map { String($0.split(separator: " ")[0]) })
        #expect(listed.isSuperset(of: videos))
        for index in 0..<11 { #expect(tracks().contains("w\(index)")) }
    }

    @Test func a14_aLookThatBreaksOffInTheSongsHasExchangedTheLists() async throws {
        var broken = 0
        for number in 0..<10 {
            let service = MadeUpService(), clock = TestClock()
            let phone = Device(service, clock), mac = Device(service, clock)
            mac.play("c", 2)
            await mac.look()
            let ours = try #require(service.ours())
            service.accounts["google-1"]?[ours.id]?.tracks.append(service.track(vid("c")))
            phone.play("a", 5)
            phone.play("b", 3)
            service.requests = 0
            service.writes = []
            service.failing = (number, .network("down"))
            await phone.look()
            guard service.requests > number, service.writes.contains(where: { $0.contains(" text ") }) else { continue }
            broken += 1
            #expect(phone.sharing.status == .shared(devices: 2, checked: phone.store.shared.lookedAt ?? .distantPast), "request \(number)")
            service.failing = nil
            await mac.look()
            #expect(mac.list == ["a 5", "b 3", "c 2"], "request \(number)")
            await phone.look(2)
            await mac.look()
            #expect(tracks(in: service).sorted() == ["a", "b", "c"], "request \(number)")
        }
        // Adding and removing.
        #expect(broken == 2)
    }

    @Test func a14_aTrackNoDeviceKnowsStays() async throws {
        let (phone, mac) = await pair()
        try change { $0.tracks.append(service.track(vid("hand"))) }
        phone.store.keepOut(vid("b"))
        for _ in 0..<3 {
            await phone.look()
            await mac.look()
        }
        #expect(tracks().sorted() == ["a", "c", "hand"])
    }

    // MARK: The rest of the shape

    @Test func aSongThePlaylistDoesNotHaveIsAskedFor() async {
        service.refusedSongs = [vid("a"), vid("x")]
        service.unknownSongs = [vid("x")]
        let phone = device(), mac = device()
        phone.play("x", 9)
        phone.play("a", 5)
        phone.play("b", 3)
        await phone.look()
        await mac.look()
        #expect(tracks() == ["b"])
        #expect(mac.list == ["a 5", "b 3"] && mac.kept == ["a", "b"])
    }

    @Test func aTextOfALaterVersionStaysAsItIs() async throws {
        let (phone, _) = await pair()
        try change { $0.description = $0.description.replacingOccurrences(of: "BoomBoomTop100 1", with: "BoomBoomTop100 2") }
        let before = phone.state
        service.writes = []
        phone.play("a")
        await phone.look()
        #expect(service.writes.isEmpty && phone.sharing.status == .failed(.newerApp) && phone.kept == before.kept)
    }

    @Test func thePlaylistIndexLeavesTheSharedListOut() async {
        let (phone, _) = await pair()
        service.accounts["google-1"]?["PLmine"] = .init(title: "Mine", description: "", tracks: [service.track(vid("c"))])
        let index = PlaylistIndex(api: DeviceAPI(service: service, backend: phone.backend))
        await index.refresh()
        #expect(!index.isSaved(vid("a")) && index.playlists(holding: vid("c")) == ["PLmine"])
    }

    @Test func itIsTimeAfterAPlayAFailureOrHalfAnHour() async {
        let phone = device()
        #expect(phone.sharing.isDue)
        phone.play("a")
        await phone.look()
        #expect(!phone.sharing.isDue)
        phone.play("a")
        #expect(phone.sharing.isDue)
        await phone.look()
        clock.pass(30 * 60)
        #expect(phone.sharing.isDue)
        service.requests = 0
        service.failing = (0, .network("down"))
        await phone.look()
        #expect(phone.sharing.isDue)
    }
}

/// The text of a record, reading it back, and the merge.
@Suite struct SharedTopTextTests {
    private let record = TopRecord(
        device: "k3J9xQ2a", version: 1_766_430_000,
        songs: [.init(id: "aaaaaaaaaa1", plays: 12), .init(id: "-_aaaaaaaa2", plays: 12), .init(id: "aaaaaaaaaa3", plays: 7)],
        out: ["aaaaaaaaaa4"])

    @Test func aRecordIsReadBackAsItWasWritten() {
        #expect(record.text.hasPrefix("device k3J9xQ2a 1766430000 0=aaaaaaaaaa4 12=aaaaaaaaaa1-_aaaaaaaa2 7=aaaaaaaaaa3 sum "))
        let text = SharedTopText.write([record])
        #expect(SharedTopText.isOurs(text) && SharedTopText.read(text) == [record])
        #expect(SharedTopText.read(text.replacingOccurrences(of: " ", with: "\n\t ")) == [record])
        #expect(!SharedTopText.isOurs("My songs") && !SharedTopText.isOurs(nil) && SharedTopText.read("").isEmpty)
        #expect(!record.text.contains { "@#:/.<>".contains($0) })
    }

    @Test func noChangedCharacterPasses() {
        let text = record.text
        for index in text.indices where text[index] != " " {
            for new in ["x", "9", "=", " "] where new != String(text[index]) {
                var changed = text
                changed.replaceSubrange(index...index, with: new)
                let read = SharedTopText.read("BoomBoomTop100 1 " + changed)
                #expect(read.isEmpty, "\(changed)")
            }
        }
        for length in 0..<text.count { #expect(SharedTopText.read("BoomBoomTop100 1 " + text.prefix(length)).isEmpty) }
    }

    @Test func theLongestRecordFits() {
        let songs = (0..<150).map { TopRecord.Entry(id: vid("s\($0)"), plays: 90_000 - $0) }
        let long = TopRecord(device: "k3J9xQ2a", version: 1_766_430_000, songs: songs, out: (0..<60).map { vid("o\($0)") })
        #expect(long.text.count <= 1600 && long.out.count == 40 && long.songs.count > 50)
        #expect(long.songs == Array(songs.prefix(long.songs.count)))
        #expect(SharedTopText.write([long, long, long]).count <= 5000)
    }

    @Test func theMergeIsTheSameInAnyOrder() {
        let one = TopRecord(device: "one", version: 1, songs: [.init(id: "x", plays: 5), .init(id: "y", plays: 3)], out: [])
        let two = TopRecord(device: "two", version: 2, songs: [.init(id: "z", plays: 5), .init(id: "y", plays: 2)], out: [])
        let three = TopRecord(device: "three", version: 3, songs: [.init(id: "w", plays: 9)], out: ["x"])
        // Equal plays: the best place in any record, then the id.
        #expect(SharedTopMerge.list([one, two]).map(\.id) == ["x", "z", "y"])
        #expect(SharedTopMerge.list([two, one]) == SharedTopMerge.list([one, two]))
        #expect(SharedTopMerge.list([one, two, three]).map(\.id) == ["w", "z", "y"])
        #expect(SharedTopMerge.list([one, two, three], letIn: ["x"]).map(\.id) == ["w", "x", "z", "y"])
    }
}
