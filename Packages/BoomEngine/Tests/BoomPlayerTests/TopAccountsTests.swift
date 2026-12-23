import BoomModels
import Foundation
import Testing
@testable import BoomPlayer

/// My Top 100 belongs to the Google account: up to six devices show one list, and one device keeps every account's own.
@MainActor
@Suite struct TopAccountsTests {
    private let service = MadeUpService()
    private let clock = TestClock()

    private func device(_ account: String? = "google-1") -> Device { Device(service, clock, account: account) }
    private var text: String { service.ours()?.playlist.description ?? "" }

    /// The file as version 6f96be7 wrote it.
    private struct Before: Codable {
        var listens: [Listen]
        var keptOut: Set<String>
        var shared: SharedTop?
    }

    /// 100 songs in the list, half of them on every device, with 30 different counts, and 10 songs kept out that others have.
    private func fill(_ index: Int) throws -> Device {
        let device = device()
        let listens = (0..<110).map { song in
            Listen(
                song: sharedSong(song.isMultiple(of: 2) ? "all\(song)" : "d\(index)s\(song)"),
                plays: 90 - (song * 7 + index * 11) % 30 * 3, lastPlayed: clock.now.addingTimeInterval(Double(-song)))
        }
        let out = Set((0..<10).map { vid("all\((index * 10 + $0) * 2)") }).intersection(listens.map(\.id))
        try device.restart(with: Before(listens: listens, keptOut: out))
        return device
    }

    private func looks(_ devices: [Device], _ times: Int) async {
        for _ in 0..<times { for device in devices { await device.look() } }
    }

    private func expectOneList(_ devices: [Device], _ comment: Comment) {
        for device in devices {
            #expect(device.list.count == devices[0].list.count && device.list == devices[0].list, comment)
            #expect(device.kept.count == device.list.count && Set(device.kept).count == device.kept.count, comment)
        }
        #expect(text.utf8.count <= 4900, comment)
    }

    @Test func a_fourDevicesShowOneList() async throws {
        let devices = try (0..<4).map(fill)
        // Two looks each are not enough for full lists: the last one to join gets its share only after the others have cut.
        await looks(devices, 3)
        expectOneList(devices, "four devices")
        service.writes = []
        await looks(devices, 2)
        #expect(service.writes.isEmpty)
        #expect(devices[0].list.count == 100 && SharedTopText.read(text).count == 4)
    }

    @Test func b_moreDevicesJoinLaterAndASeventhBreaksNothing() async throws {
        var devices = try (0..<4).map(fill)
        await looks(devices, 3)
        for count in 5...6 {
            devices.append(try fill(count - 1))
            await looks([devices[count - 1]], 1)
            await looks(devices, 3)
            expectOneList(devices, "\(count) devices")
            #expect(devices[0].list.count == 100 && SharedTopText.read(text).count == count)
            service.writes = []
            await looks(devices, 2)
            #expect(service.writes.isEmpty, "\(count) devices")
        }
        let oldest = try #require(SharedTopText.read(text).last?.device)
        let seventh = try fill(6)
        await looks([seventh], 1)
        let records = SharedTopText.read(text)
        #expect(records.count == 6 && !records.contains { $0.device == oldest })
        #expect(records.contains { $0.device == seventh.store.shared.device } && text.utf8.count <= 4900)
        let six = devices.filter { $0.store.shared.device != oldest } + [seventh]
        await looks(six, 3)
        expectOneList(six, "the seventh joined")
    }

    @Test func b_twoDevicesThatJoinAtOnceBothGetIn() async throws {
        var devices = try (0..<4).map(fill)
        await looks(devices, 3)
        devices += [try fill(4), try fill(5)]
        await looks(Array(devices.suffix(2)), 1)
        await looks(devices, 4)
        expectOneList(devices, "two at once")
        #expect(SharedTopText.read(text).count == 6)
    }

    @Test func c_aNewDeviceShowsTheAccountsList() async throws {
        let mac = try fill(0)
        await mac.look()
        service.history = [sharedSong("h")]
        let phone = device()
        await phone.sharing.startFromHistory()
        #expect(phone.store.listens.isEmpty)
        await phone.look()
        // The account has a list: nothing is made up from the history.
        await phone.sharing.startFromHistory()
        #expect(phone.list == mac.list && phone.kept == mac.kept && phone.store.listens.isEmpty)
        #expect(SharedTopText.read(text).count == 1)
    }

    @Test func c_theFirstDeviceOfAnAccountStartsFromItsHistory() async {
        service.history = [sharedSong("h"), sharedSong("i")]
        let phone = device()
        await phone.look()
        await phone.sharing.startFromHistory()
        #expect(phone.list == ["h 1", "i 1"] && SharedTopText.read(text).count == 1)
    }

    @Test func anEmptyHistoryStartsNoOtherLook() async {
        // Every look changes the status, and every change of the status asks for the history again.
        let phone = device()
        await phone.look()
        let status = phone.sharing.status
        clock.pass(1)
        await phone.sharing.startFromHistory()
        #expect(phone.store.listens.isEmpty && phone.sharing.status == status)
    }

    @Test func aLookThatChangesNothingStartsNoOtherLook() async throws {
        // Every look writes down when it was, in the same file that says whose counts these are.
        let phone = device()
        phone.play("a", 2)
        await looks([phone], 2)
        service.onRequest = { [clock] _ in await clock.pass(1) }
        let before = service.requests
        await phone.sharing.look()
        let oneLook = service.requests - before
        phone.sharing.start()
        #expect(await eventually { service.requests == before + 2 * oneLook })
        try await Task.sleep(for: .milliseconds(500))
        #expect(service.requests == before + 2 * oneLook)

        // Another account is still noticed.
        await phone.signIn("google-2", profile: "p1")
        #expect(await eventually { phone.sharing.status != .waiting })
    }

    @Test func d_twoAccountsOnOneDevice() async {
        let phone = device(), mac = device()
        phone.play("a", 5)
        phone.store.keepOut(vid("x"))
        mac.play("m", 3)
        await looks([mac, phone], 2)
        let first = phone.state
        #expect(first.list == ["a 5", "m 3"])

        await phone.signIn("google-2", profile: "p1")
        #expect(phone.list.isEmpty && phone.store.keptOut.isEmpty && phone.sharing.status == .waiting)
        phone.play("b", 2)
        phone.play("a")
        await phone.look()
        #expect(phone.list == ["b 2", "a 1"] && phone.kept == ["b", "a"])
        let other = service.ours("google-2")?.playlist
        #expect(other?.tracks.map(\.videoId).sorted() == [vid("a"), vid("b")])
        #expect(SharedTopText.read(other?.description).map(\.songs) == [[.init(id: vid("b"), plays: 2), .init(id: vid("a"), plays: 1)]])
        // The first account's songs stay on the phone.
        #expect(Set(phone.downloads.items.map(\.id)) == [vid("a"), vid("m"), vid("b")])

        service.writes = []
        await phone.use("default")
        #expect(phone.list == first.list && phone.kept == first.kept)
        #expect(phone.store.listens == first.listens && phone.store.keptOut == first.keptOut)
        await phone.look()
        #expect(phone.list == first.list && service.writes.isEmpty)
        // It holds after the app was closed, for both.
        phone.restart()
        #expect(phone.list == first.list)
        await phone.use("p1")
        #expect(phone.list == ["b 2", "a 1"] && phone.kept == ["b", "a"])
        #expect(phone.downloads.collections.count == 2)
        phone.store.keepsTopDownloaded = false
        #expect(phone.downloads.collections.isEmpty && phone.downloads.items.isEmpty)
    }

    /// Whether the handle of each account that signs in is known at once, or only after some plays.
    @Test(arguments: [true, false]) func e_anotherAccountInTheSameProfileAndBack(isKnown: Bool) async {
        let phone = device(), mac = device()
        phone.play("a", 5)
        mac.play("m", 3)
        await looks([mac, phone], 2)
        func signIn(_ account: String, _ plays: () -> Void) async {
            if isKnown {
                await phone.signIn(account)
                plays()
            } else {
                service.unknownAccounts = [account]
                await phone.signIn(account)
                plays()
                service.writes = []
                await phone.look()
                #expect(service.writes.isEmpty && phone.sharing.status == .failed(.unreachable))
                service.unknownAccounts = []
            }
            await phone.look()
        }

        await phone.backend.signOut()
        #expect(phone.list == ["a 5", "m 3"] && phone.sharing.status == .signedOut)
        // Signed out, the last account's part goes on counting.
        phone.play("a")
        await signIn("google-2") { phone.play("b", 2) }
        #expect(phone.list == ["b 2"] && phone.kept == ["b"])
        #expect(service.ours("google-2")?.playlist.tracks.map(\.videoId) == [vid("b")])

        await phone.backend.signOut()
        await signIn("google-1") { phone.play("c", 1) }
        #expect(phone.list == ["a 6", "m 3", "c 1"] && phone.kept == ["a", "m", "c"])
        await mac.look()
        #expect(mac.list == phone.list && SharedTopText.read(text).count == 2)
        #expect(phone.downloads.collections.count == 2)
    }

    @Test func e_anAccountWithoutAHandleNeverHandsItsSongsOn() async {
        service.accountsWithoutHandle = ["google-1", "google-2"]
        let phone = device()
        phone.play("a", 5)
        await phone.look()
        phone.restart()
        #expect(phone.list == ["a 5"])
        await phone.backend.signOut()
        #expect(phone.list == ["a 5"])
        await phone.signIn("google-2")
        await phone.look()
        #expect(phone.list.isEmpty && service.playlists("google-2").isEmpty)
    }

    @Test func e_theAccountChangesWhileARequestHangs() async {
        for number in 0..<8 {
            let service = MadeUpService(), clock = TestClock()
            let phone = Device(service, clock), mac = Device(service, clock)
            mac.play("m", 4)
            await mac.look()
            phone.play("a", 5)
            let backend = phone.backend, sharing = phone.sharing
            service.requests = 0
            service.onRequest = { asked in
                guard asked == number else { return }
                await backend.signOut()
                // What the app does at every change of account; the look that hangs is still running.
                await sharing.look()
                await backend.signIn("google-2", profile: "default")
            }
            await phone.look()
            service.onRequest = nil
            guard backend.activeAccount == "google-2" else { continue }
            await phone.look(2)
            #expect(phone.list.isEmpty && service.playlists("google-2").isEmpty, "request \(number)")
            await phone.backend.signOut()
            await phone.signIn("google-1")
            await phone.look()
            #expect(phone.list == ["a 5", "m 4"], "request \(number)")
        }
    }

    @Test func e_whatWasCountedBeforeAnySignInGoesToTheFirstAccount() async {
        let phone = device(nil)
        phone.play("a", 2)
        phone.restart()
        await phone.signIn("google-1")
        #expect(phone.list == ["a 2"])
        await phone.signIn("google-2", profile: "p1")
        #expect(phone.list.isEmpty)
    }

    /// The version before, on an account with another device: 90 songs counted, 2 kept out, 100 in the list and on the phone.
    private func before(on phone: Device, shared: Bool, account: String? = "default") throws -> Before {
        let listens = (0..<90).map {
            Listen(song: sharedSong("s\($0)"), plays: 200 - $0, lastPlayed: clock.now.addingTimeInterval(Double(-$0)))
        }
        var known = SharedTop()
        known.account = account
        known.tried = 1_700_000_000
        known.others = [TopRecord(
            device: "theOther", version: 1_700_000_000, songs: (0..<30).map { .init(id: vid("o\($0)"), plays: 50 - $0) }, out: [])]
        known.songs = Dictionary(uniqueKeysWithValues: (0..<30).map { (vid("o\($0)"), sharedSong("o\($0)")) })
        let before = Before(listens: listens, keptOut: [vid("s3"), vid("s4")], shared: shared ? known : nil)
        phone.downloads.sync(
            (listens.filter { !before.keptOut.contains($0.id) }.map(\.song) + (shared ? (0..<12).map { sharedSong("o\($0)") } : [])),
            as: DownloadCollection(id: "boom.top100", kind: .playlist, title: "My Top 100"))
        try phone.restart(with: before)
        return before
    }

    @Test(arguments: [true, false], [true, false]) func f_theFileOfTheVersionBeforeLosesNothing(shared: Bool, signedIn: Bool) async throws {
        let phone = device(signedIn ? "google-1" : nil)
        let file = phone.file, onPhone = Set((shared ? (0..<12).map { vid("o\($0)") } : [])
            + (0..<90).filter { $0 != 3 && $0 != 4 }.map { vid("s\($0)") })
        let before = try before(on: phone, shared: shared)
        func expectAll(_ when: Comment) {
            #expect(phone.store.listens == before.listens && phone.store.keptOut == before.keptOut, when)
            #expect(Set(phone.downloads.items.map(\.id)) == onPhone, when)
            #expect(Set(phone.kept.map(vid)) == onPhone && phone.store.collectionID == "boom.top100", when)
        }
        expectAll("at the first start")
        if let known = before.shared { #expect(phone.store.shared.device == known.device && phone.store.shared.tried == known.tried) }
        await phone.session.refreshAccount()
        expectAll("the handle is known")
        phone.restart()
        expectAll("at the second start")
        service.failing = (service.requests, .network("down"))
        await phone.look()
        expectAll("after a look that failed")
        phone.play("s0")
        // The old file is still there, as it was.
        let copy = file.deletingLastPathComponent().appending(path: "Listening-before-1.1.json")
        let old = try JSONDecoder().decode(Before.self, from: Data(contentsOf: copy))
        #expect(old.listens == before.listens && old.keptOut == before.keptOut && old.shared == before.shared)
        phone.restart()
        #expect(phone.list.first == "s0 201" && phone.store.listens.count == 90)
        // Signing in again finds it all, and another account none of it.
        if !signedIn { await phone.signIn("google-1") }
        #expect(phone.list.first == "s0 201")
        await phone.signIn("google-2", profile: "p1")
        #expect(phone.list.isEmpty && Set(phone.downloads.items.map(\.id)) == onPhone)
    }

    /// Word for word what 6f96be7 wrote. A field that this version cannot do without would make it a new device, and its own
    /// old record would count twice.
    @Test func f_theDeviceStaysTheSameOne() async throws {
        let phone = device()
        let listens = String(decoding: try JSONEncoder().encode([Listen(song: sharedSong("a"), plays: 5, lastPlayed: clock.now)]), as: UTF8.self)
        try Data("""
            {"listens":\(listens),"keptOut":["\(vid("x"))"],"shared":{"device":"abcDEF12","tried":1766430000,"account":"default",
            "playlist":{"id":"PLold","wasSeen":true,"missed":0},"ours":["PLold"],"others":[],"songs":{},"adds":{},"asked":{},
            "wrote":{"abcDEF12":1766430000},"unkept":0}}
            """.utf8).write(to: phone.file)
        phone.restart()
        #expect(phone.store.shared.device == "abcDEF12" && phone.store.shared.playlist?.id == "PLold")
        let record = TopRecord(device: "abcDEF12", version: 1_766_430_000, songs: [.init(id: vid("a"), plays: 5)], out: [])
        service.accounts["google-1"] = ["PLold": .init(title: "My Top 100", description: SharedTopText.write([record]))]
        await phone.look()
        #expect(phone.list == ["a 5"] && phone.store.keptOut == [vid("x")] && text == SharedTopText.write([record]))
    }

    @Test func f_theOldListGoesToTheAccountItWasSharedWith() async throws {
        let phone = device("google-2")
        phone.backend.signIn("google-1", profile: "p1")
        _ = try before(on: phone, shared: true, account: "default")
        await phone.session.refreshAccount()
        #expect(phone.list.isEmpty && phone.downloads.items.count == 100)
        await phone.use("default")
        #expect(phone.list.count == 100 && phone.list.first == "s0 200" && phone.kept.count == 100)
    }

    @Test func f_recordsOfAnAccountThatIsGoneGiveWayToTheFirstOneRead() async throws {
        let phone = device("google-2")
        _ = try before(on: phone, shared: true, account: nil)
        #expect(phone.list.contains("o0 50"))
        await phone.look()
        #expect(phone.list.count == 88 && !phone.list.contains("o0 50") && phone.list.first == "s0 200")
        #expect(service.ours("google-2")?.playlist.description.contains("o0--") == false)
    }

    @Test func g_theFortyFirstSongStaysOutAndAFailedLookChangesNothing() async throws {
        let phone = device(), mac = device()
        let listens = (0..<100).map { Listen(song: sharedSong("s\($0)"), plays: 300 - $0 / 2, lastPlayed: clock.now) }
        try mac.restart(with: Before(listens: listens, keptOut: []))
        await looks([mac, phone], 1)
        #expect(phone.kept.count == 100)
        let out = (0..<41).map { vid("s\($0)") }
        phone.store.removeDownloads(Set(out))
        await looks([phone, mac], 2)
        #expect(Set(phone.kept.map(vid)).isDisjoint(with: out) && phone.kept.count == 59)
        #expect(SharedTopText.read(text).first { $0.device == phone.store.shared.device }?.out.count == 40)

        for number in 0..<6 {
            mac.play("n\(number)", 400)
            await mac.look()
            let before = phone.state
            service.failing = (service.requests + number, .network("down"))
            await phone.look()
            service.failing = nil
            // Up to and including the writing of the text a failure changes nothing.
            if phone.store.shared.problem != nil { #expect(phone.state == before, "request \(number)") }
            await phone.look()
            #expect(phone.list.contains("n\(number) 400"))
        }
    }

    /// A song that is kept out is cut from the others' records first. Its mark stays all the same, or it would come back.
    @Test func g_aSongKeptOutStaysOutWhenTheOthersCutIt() async throws {
        let phone = device(), mac = device()
        // Too long for one record, so that the Mac has to cut three songs.
        let listens = (0..<100).map { Listen(song: sharedSong("s\($0)"), plays: 300 - $0, lastPlayed: clock.now) }
        try mac.restart(with: Before(listens: listens, keptOut: []))
        await looks([mac, phone], 1)
        phone.store.removeDownloads(Set((0..<10).map { vid("s\($0)") }))
        await looks([phone, mac], 2)
        service.writes = []
        await looks([phone, mac], 3)
        #expect(service.writes.isEmpty && phone.list == mac.list && mac.list.count == 90 && mac.list.first == "s10 290")
        // Let in again here, it is in again on both.
        phone.downloads.download(sharedSong("s9"))
        await looks([phone, mac], 3)
        #expect(mac.list.first == "s9 291" && phone.list == mac.list)
    }

    /// Whatever the devices hold, they come to rest with one list.
    @Test(arguments: 0..<12) func b_devicesOfAnyKindComeToRest(seed: Int) async throws {
        var state = UInt64(seed + 1)
        func random(_ below: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(state >> 33) % below
        }
        let devices = try (0..<(2 + seed % 5)).map { _ in
            let device = device(), counts = 1 + random(100)
            var listens: [Listen] = []
            for song in 0..<200 where random(3) > 0 {
                listens.append(Listen(song: sharedSong("s\(song)"), plays: 1 + random(counts), lastPlayed: clock.now))
            }
            let out = Set((0..<random(60)).map { _ in vid("s\(random(200))") })
            try device.restart(with: Before(listens: listens, keptOut: out))
            return device
        }
        await looks(devices, 8)
        service.writes = []
        await looks(devices, 2)
        #expect(service.writes.isEmpty && text.utf8.count <= 4900)
        let records = devices.map { device in SharedTopMerge.list(device.store.shared.others
            + [device.store.ownRecord(version: 0, others: device.store.shared.others)]) }
        #expect(records.allSatisfy { $0 == records[0] })
    }

    @Test func h_theSameTextOnEveryPlatform() {
        let one = TopRecord(
            device: "k3J9xQ2a", version: 1_766_430_000,
            songs: [.init(id: "aaaaaaaaaa1", plays: 12), .init(id: "-_aaaaaaaa2", plays: 12), .init(id: "aaaaaaaaaa3", plays: 7)],
            out: ["aaaaaaaaaa4"])
        let two = TopRecord(device: "Zz9", version: 1_766_430_001, songs: [], out: [])
        let text = """
            BoomBoom keeps this list the same on your devices. Please leave the lines below as they are.

            BoomBoomTop100 1
            device Zz9 1766430001 sum 2cf933a2
            device k3J9xQ2a 1766430000 0=aaaaaaaaaa4 12=aaaaaaaaaa1-_aaaaaaaa2 7=aaaaaaaaaa3 sum 3e7ae62e
            """
        #expect(SharedTopText.write([one, two]) == text)
        #expect(SharedTopText.read(text) == [two, one])
    }

    @Test func h_whatIsCutFirst() {
        let songs = (0..<10).map { TopRecord.Entry(id: vid("s\($0)"), plays: 20 - $0) }
        let list = [songs[9], songs[0], songs[8]] + songs[1..<5]
        func cut(_ limit: Int, out: [String] = []) -> TopRecord {
            TopRecord(device: "k3J9xQ2a", version: 0, songs: songs, out: out, limit: limit, list: list)
        }
        // 39 characters without songs; every song here has 14 or 15 with its count.
        #expect(cut(1600).songs == songs)
        #expect(cut(39 + 9 * 15).songs.map(\.id) == songs.filter { $0 != songs[7] }.map(\.id))
        #expect(cut(39 + 3 * 15).songs == [songs[0], songs[8], songs[9]])
        #expect(cut(39 + 14, out: [vid("x"), vid("y")]).out == [vid("x")])
        #expect(cut(0, out: [vid("x")]).isEmpty)
    }
}
