package io.github.boomboom.logic

import io.github.boomboom.logic.TopSharing.Problem
import io.github.boomboom.logic.TopSharing.Status
import io.github.boomboom.models.MusicAPIError
import io.github.boomboom.models.PlaylistPrivacy
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** Two or more devices, one made-up account. The cases and their names are those of TopSharingTests.swift. */
@OptIn(ExperimentalCoroutinesApi::class)
class TopSharingTests {
    private val service = MadeUpService()
    private val clock = TestClock()

    private fun TestScope.device(account: String? = "google-1") = Device(this, service, clock, account)

    private suspend fun looks(vararg devices: Device, times: Int = 1) = repeat(times) { devices.forEach { it.look() } }

    /** Two devices with a×5, b×3 and b×4, c×2, after each has looked twice. */
    private suspend fun TestScope.pair(): Pair<Device, Device> {
        val phone = device()
        val mac = device()
        phone.play("a", 5)
        phone.play("b", 3)
        mac.play("b", 4)
        mac.play("c", 2)
        looks(phone, mac, times = 2)
        return phone to mac
    }

    private fun tracks(service: MadeUpService = this.service): List<String> =
        service.ours()?.second?.tracks.orEmpty().map { it.videoId.trim('-') }

    private fun change(service: MadeUpService = this.service, work: MadeUpService.Playlist.() -> MadeUpService.Playlist) =
        service.change(service.ours()!!.first, work = work)

    private val text: String get() = service.ours()?.second?.description.orEmpty()
    private fun names(device: Device) = device.list.map { it.substringBefore(" ") }

    private fun assertShared(devices: Int, device: Device, message: String? = null) =
        assertEquals(devices, assertIs<Status.Shared>(device.status, message).devices, message)

    private fun plain(listens: Int, plays: (Int) -> Int, name: String = "s") =
        (0 until listens).map { Listen(sharedSong("$name$it"), plays = plays(it), lastPlayed = clock.now) }

    // 1 and 2

    @Test
    fun a01_bothDevicesShowAndKeepTheSameList() = runTest {
        val (phone, mac) = pair()
        for (device in listOf(phone, mac)) {
            assertEquals(listOf("b 7", "a 5", "c 2"), device.list)
            assertEquals(listOf("b", "a", "c"), device.kept)
            assertTrue(device.downloads.items.size == 3 && device.downloads.items.all { it.isDownloaded })
            assertShared(2, device)
        }
        assertEquals(listOf("a", "b", "c"), tracks().sorted())
        // The titles of the other device's songs came along, without their place in the playlist.
        assertEquals("Song c" to null, phone.store.top.last().song.let { it.title to it.setVideoId })
    }

    @Test
    fun a01_theListStaysOfflineSignedOutAndAfterARestart() = runTest {
        val (phone, _) = pair()
        phone.backend.signOut()
        phone.restart()
        assertEquals(listOf("b 7", "a 5", "c 2"), phone.list)
        assertEquals(listOf("b", "a", "c"), phone.kept)
        assertEquals(Status.SignedOut, phone.status)
        phone.play("c", 9)
        assertEquals(listOf("c 11", "b 7", "a 5"), phone.list)
    }

    @Test
    fun a01_aDeviceThatPlayedNothingKeepsTheOthersListAfterARestart() = runTest {
        val phone = device()
        val mac = device()
        phone.play("a", 5)
        looks(phone, mac)
        assertTrue(mac.list == listOf("a 5") && mac.kept == listOf("a"))
        mac.restart()
        // Its kept songs are the phone's, not lost counts of its own.
        assertTrue(mac.store.listens.isEmpty() && mac.list == listOf("a 5") && mac.kept == listOf("a"))
        looks(mac, phone)
        assertEquals(listOf("a 5"), phone.list)
    }

    @Test
    fun a02_lookingAgainWithoutAPlayWritesNothing() = runTest {
        val (phone, mac) = pair()
        service.writes.clear()
        repeat(5) {
            looks(phone, mac)
            clock.pass(3600)
        }
        assertEquals(emptyList(), service.writes)
    }

    // 3

    @Test
    fun a03_bothWriteAtTheSameTime() = runTest {
        val (phone, mac) = pair()
        phone.play("p", 3)
        mac.play("m", 4)
        // The Mac reads and writes in full between the phone's read and its write.
        service.beforeWrite = "text" to { mac.look() }
        phone.look()
        assertNull(service.beforeWrite)
        for (device in listOf(phone, mac)) assertTrue(device.kept.containsAll(listOf("a", "b", "c")))
        assertTrue("p" in phone.kept && "m" in mac.kept)
        looks(mac, phone, times = 2)
        assertEquals(listOf("b 7", "a 5", "m 4", "p 3", "c 2"), phone.list)
        assertEquals(phone.list, mac.list)
        assertEquals(2, SharedTopText.read(text).size)
        assertEquals(listOf("a", "b", "c", "m", "p"), tracks().sorted())
        assertTrue(phone.shared.pausedUntil == null && mac.shared.pausedUntil == null)
    }

    @Test
    fun a03_twoDevicesThatEachMadeAPlaylistFindOneList() = runTest {
        val phone = device()
        val mac = device()
        phone.play("a", 5)
        mac.play("b", 4)
        service.beforeWrite = "create" to { mac.look() }
        phone.look()
        assertEquals(2, service.playlists().size)
        looks(phone, mac, times = 3)
        assertEquals(listOf("a 5", "b 4"), phone.list)
        assertEquals(phone.list, mac.list)
        assertEquals(2, service.playlists().size)
        service.writes.clear()
        looks(phone, mac)
        assertEquals(emptyList(), service.writes)
    }

    // 4

    private enum class Damage { CUT, CHANGED_CHARACTER, EMPTIED, SPACES, DELETED }

    @Test
    fun a04_damageInTheAccountCostsNothing() = runTest {
        for (damage in Damage.entries) {
            service.accounts.clear()
            val (phone, mac) = pair()
            val before = phone.state to mac.state
            val id = service.ours()!!.first
            change {
                when (damage) {
                    Damage.CUT -> copy(description = description.dropLast(20))
                    Damage.CHANGED_CHARACTER -> copy(description = description.replace(vid("b"), vid("x")))
                    Damage.EMPTIED -> copy(description = "")
                    Damage.SPACES -> copy(description = description.replace("\n", "   "))
                    Damage.DELETED -> this
                }
            }
            if (damage == Damage.DELETED) service.accounts.getValue("google-1").remove(id)
            service.writes.clear()
            repeat(4) {
                phone.look()
                assertEquals(before.first, phone.state, "$damage")
                mac.look()
                assertEquals(before.second, mac.state, "$damage")
            }
            if (damage == Damage.SPACES) assertEquals(emptyList(), service.writes)
            // The account holds both records again, in one playlist of ours.
            assertEquals(2, SharedTopText.read(text).size, "$damage")
            assertEquals(listOf("a", "b", "c"), tracks().sorted(), "$damage")
            assertEquals(1, service.playlists().values.count { SharedTopText.isOurs(it.description) }, "$damage")
            // Without its marker the first one is not ours to write to any more.
            if (damage == Damage.EMPTIED) assertTrue(service.writes.none { it.endsWith(id) })
            service.writes.clear()
            looks(phone, mac)
            assertEquals(emptyList(), service.writes, "$damage")
        }
    }

    // 5

    @Test
    fun a05_theOwnersOwnPlaylistIsNeverWritten() = runTest {
        for (isListed in listOf(true, false)) {
            service.accounts["google-1"] = mutableMapOf(
                "PLa" to MadeUpService.Playlist("My Top 100", "Mine", tracks = listOf(service.track(vid("z")))),
            )
            service.listsNewPlaylists = isListed
            service.writes.clear()
            val phone = device()
            phone.play("a", 2)
            phone.look(5)
            assertEquals(2, service.playlists().size)
            val own = service.playlists().getValue("PLa")
            assertEquals("Mine" to listOf(vid("z")), own.description to own.tracks.map { it.videoId })
            assertTrue(service.writes.none { it.endsWith("PLa") })
            assertEquals(1, service.writes.count { "create" in it })
            assertEquals(service.playlists().keys - "PLa", phone.store.state.value.sharedPlaylists)
            assertEquals(listOf("a 2"), phone.list)
        }
    }

    @Test
    fun a05_aPlaylistThatNeverShowsItsMarkerIsNotMadeAgain() = runTest {
        service.keepsText = { "" }
        val phone = device()
        phone.play("a", 2)
        repeat(10) {
            phone.look()
            clock.pass(4 * 3600)
        }
        assertEquals(1, service.playlists().size)
        assertEquals(Status.Failed(Problem.NOT_KEPT), phone.status)
        assertEquals(listOf("a 2"), phone.list)
    }

    // 6

    /** Every request of a look fails once, in each way; the look after it succeeds. */
    @Test
    fun a06_aFailureAtAnyRequestChangesNothingHere() = runTest {
        for (error in listOf(MusicAPIError.Network("down"), MusicAPIError.SignedOut, MusicAPIError.Unauthorized)) {
            var number = 0
            while (number < 40) {
                val service = MadeUpService()
                val phone = Device(this, service, clock)
                val mac = Device(this, service, clock)
                phone.play("a", 5)
                phone.look()
                phone.play("b", 6)
                phone.play("a2")
                phone.store.keepOut(vid("a"))
                looks(mac, phone)
                mac.play("c", 2)
                // There is news to read and to write; "a" is on its way out.
                // A second copy of a listed song makes the look end with a removal.
                change(service) { copy(tracks = tracks + service.track(vid("b"))) }
                val before = mac.state
                assertEquals(listOf("a 5", "c 2"), before.list)
                service.requests = 0
                service.failing = number to error
                mac.look()
                val didFail = service.requests > number
                val at = "$error at request $number"
                if (didFail && number <= 3) {
                    assertEquals(before, mac.state, at)
                    assertEquals(Status.Failed(Problem.UNREACHABLE), mac.status, at)
                } else {
                    // The text is written: the lists are exchanged, whatever happens to the songs.
                    assertEquals(listOf("b 6", "c 2", "a2 1"), mac.list, at)
                    assertShared(2, mac, at)
                }
                service.failing = null
                mac.look(2)
                phone.look(2)
                mac.look()
                assertEquals(listOf("b 6", "c 2", "a2 1"), mac.list, at)
                assertEquals(mac.list to mac.kept, phone.list to phone.kept, at)
                assertEquals(1, service.playlists().size, at)
                assertEquals(listOf("a2", "b", "c"), tracks(service).sorted(), at)
                assertShared(2, mac, at)
                if (!didFail) break
                number += 1
            }
            // Two library pages, the playlist, the text, adding, removing.
            assertEquals(6, number)
        }
    }

    @Test
    fun a06_aFailureWhileTheFirstPlaylistIsMade() = runTest {
        for (number in 0 until 3) {
            val service = MadeUpService()
            val phone = Device(this, service, clock)
            phone.play("a", 5)
            val before = phone.state
            service.failing = number to MusicAPIError.Network("down")
            phone.look()
            assertEquals(before, phone.state)
            service.failing = null
            phone.look(2)
            assertEquals(1, service.playlists().size)
            assertEquals(listOf("a"), tracks(service))
            assertEquals(2, service.writes.size, "${service.writes}")
        }
    }

    @Test
    fun a06_signedOutOrSwitchedOffNothingIsAsked() = runTest {
        val phone = device(null)
        phone.sharing.start()
        runCurrent()
        phone.play("a", 2)
        phone.look()
        advanceTimeBy(3_600_000)
        assertEquals(0, service.requests)
        assertEquals(listOf("a 2") to Status.SignedOut, phone.list to phone.status)
        val (one, two) = pair()
        one.store.sharesTop = false
        assertEquals(listOf("a 5", "b 3"), one.list)
        assertEquals(listOf("a", "b"), one.kept)
        service.requests = 0
        one.look()
        one.sharing.start()
        one.sharing.lookSoon()
        advanceTimeBy(3_600_000)
        assertEquals(0 to Status.Off, service.requests to one.status)
        one.restart()
        assertFalse(one.store.sharesTop)
        assertEquals(listOf("a 5", "b 3"), one.list)
        one.store.sharesTop = true
        assertEquals(two.list to two.kept, one.list to one.kept)

        // Not even whose account it is.
        service.unknownAccounts = setOf("google-3")
        val unnamed = device("google-3")
        unnamed.store.sharesTop = false
        service.unknownAccounts = emptySet()
        unnamed.look()
        assertNull(unnamed.session.state.value.account)
        unnamed.store.sharesTop = true
        unnamed.look()
        assertEquals("google-3", unnamed.session.state.value.account?.name)
    }

    // 7

    @Test
    fun a07_aSongTakenOutOnOneDeviceIsGoneOnBoth() = runTest {
        val (phone, mac) = pair()
        phone.store.keepOut(vid("b"))
        assertEquals(listOf("a 5", "c 2") to listOf("a", "c"), phone.list to phone.kept)
        looks(phone, mac)
        assertEquals(listOf("a 5", "c 2") to listOf("a", "c"), mac.list to mac.kept)
        assertFalse(vid("b") in mac.onPhone)
        assertEquals(listOf("a", "c"), tracks().sorted())
        // Taken off a device that never played it, in the way the Downloads page does it.
        mac.store.removeDownloads(setOf(vid("a")))
        looks(mac, phone)
        assertEquals(listOf("c 2") to listOf("c"), phone.list to phone.kept)
        assertEquals(phone.list, mac.list)
    }

    @Test
    fun a07_aSongDownloadedByItselfStaysOnThisDevice() = runTest {
        val (phone, mac) = pair()
        mac.downloads.download(sharedSong("b"))
        phone.store.keepOut(vid("b"))
        looks(phone, mac, times = 2)
        assertEquals(listOf("a 5", "c 2"), phone.list)
        assertTrue("b 4" in mac.list && "b" in mac.kept && vid("b") in mac.onPhone)
        // What this device lets in is its own affair: the account has the list of all.
        assertEquals(listOf("a", "c"), tracks().sorted())
    }

    @Test
    fun a07_aSecondDeviceNeverShortensTheList() = runTest {
        for (marks in listOf(0, 10, 20, 40)) for (spread in listOf(30, 60, 100)) {
            service.accounts.clear()
            val phone = device()
            val mac = device()
            phone.restart(plain(150, { maxOf(1, spread - it * spread / 100) }), (0 until marks).map { vid("o$it") }.toSet())
            mac.play("m")
            looks(phone, mac, times = 2)
            assertEquals(100, phone.kept.size, "$marks marks, $spread counts")
        }
    }

    @Test
    fun a07_moreSongsTakenOutThanARecordHoldsStayOut() = runTest {
        val phone = device()
        val mac = device()
        mac.restart(plain(60, { 70 - it }))
        looks(mac, phone, times = 2)
        assertEquals(60, phone.kept.size)
        val out = (0 until 45).map { "s$it" }.toSet()
        for (name in out) phone.store.removeDownloads(setOf(vid(name)))
        looks(phone, mac, times = 2)
        assertEquals(emptySet(), phone.kept.toSet() intersect out)
    }

    @Test
    fun a07_theFirstLookThatSeesTheSongWritesTheMark() = runTest {
        val phone = device()
        val mac = device()
        // The phone knows the account already, so what it remembers of the others is behind.
        phone.play("a")
        phone.look()
        mac.play("b", 4)
        mac.look()
        phone.store.keepOut(vid("b"))
        phone.look()
        assertEquals(listOf(vid("b")), SharedTopText.read(text).flatMap { it.out })
    }

    @Test
    fun a07_aSongNobodyElseHasIsNotNamed() = runTest {
        val (phone, mac) = pair()
        phone.store.keepOut(vid("z"))
        looks(phone, mac)
        assertFalse(vid("z") in text)
    }

    // 8

    @Test
    fun a08_aFileOfTheVersionBeforeAndOneOfThisAreRead() = runTest {
        val (phone, _) = pair()
        phone.store.keepOut(vid("z"))
        val listens = phone.store.listens
        val before = phone.state
        phone.restart()
        assertEquals(before, phone.state)
        phone.restart(listens, setOf(vid("y")))
        assertEquals(listens to setOf(vid("y")), phone.store.listens to phone.store.keptOut)
        assertEquals(listOf("a 5", "b 3"), phone.list)
    }

    @Test
    fun a08_aDamagedSharedPartNeverCostsTheCounts() = runTest {
        val (phone, _) = pair()
        val before = phone.store.listens
        val file = BoomJson.parseToJsonElement(phone.file.readText()).jsonObject
        val part = file.getValue("part").jsonObject
        assertTrue("shared" in part)
        val damaged = JsonObject(part + ("shared" to JsonObject(mapOf("device" to JsonPrimitive(5)))))
        phone.file.writeText(JsonObject(file + ("part" to damaged)).toString())
        phone.restart()
        assertTrue(before.isNotEmpty())
        assertEquals(before, phone.store.listens)
    }

    // 9

    @Test
    fun a09_theLargestListsFitAndAFourthDeviceSettles() = runTest {
        val devices = (0 until 4).map { device() }
        // Every song with its own number of plays is the longest text there is.
        fun fill(index: Int) =
            devices[index].restart(plain(400, { maxOf(1, 100 - it) }, "d${index}s"), (300 until 345).map { vid("d${index}s$it") }.toSet())
        for (index in 0 until 3) fill(index)
        val three = devices.take(3).toTypedArray()
        looks(*three, times = 3)
        assertEquals(3, SharedTopText.read(text).size)
        assertTrue(text.length <= 4900)
        assertEquals(100, devices[0].list.size)
        assertEquals(1, three.map { it.list }.toSet().size)
        assertTrue(tracks().size == 100 && tracks().toSet().size == 100)

        fill(3)
        devices[3].look()
        assertTrue(text.length <= 4900)
        looks(*three, times = 3)
        service.writes.clear()
        looks(*three, times = 4)
        assertEquals(emptyList(), service.writes)
        assertEquals(1, three.map { it.list }.toSet().size)
    }

    // 10

    @Test
    fun a10_theAccountChangesInTheMiddleOfALook() = runTest {
        for (number in 0 until 8) {
            val service = MadeUpService()
            val phone = Device(this, service, clock)
            val mac = Device(this, service, clock)
            mac.play("m", 3)
            looks(mac, phone)
            phone.play("a", 5)
            // The listener switches while this request is on its way.
            service.requests = 0
            service.onRequest = { asked ->
                if (asked == number && phone.backend.activeAccount == "google-1") phone.backend.signIn("google-2", profile = "p1")
            }
            phone.look()
            service.onRequest = null
            assertTrue(service.playlists("google-2").isEmpty(), "request $number")
            assertTrue(service.writes.none { it.startsWith("google-2") })
            if (phone.backend.activeAccount == "google-1") continue
            // Back in the first account, it goes on.
            phone.backend.switchProfile("default")
            phone.look()
            assertEquals(listOf("a 5", "m 3"), phone.list, "request $number")
        }
    }

    @Test
    fun a10_aCopiedLibraryBecomesADeviceOfItsOwn() = runTest {
        val phone = device()
        phone.play("a", 2)
        phone.look()
        val copy = Device(this, service, clock, copyOf = phone)
        phone.play("a")
        looks(phone, copy)
        assertNotEquals(phone.shared.device, copy.shared.device)
        phone.look()
        assertEquals(listOf("a 5"), phone.list)
        assertEquals(phone.list, copy.list)
    }

    // 11

    @Test
    fun a11_aRefusedSongIsLeftAndTheOthersAreAdded() = runTest {
        service.refusedSongs = setOf(vid("s7"))
        val phone = device()
        for (index in 0 until 30) phone.play("s$index")
        phone.look()
        assertEquals(29, tracks().size)
        assertFalse("s7" in tracks())
        service.writes.clear()
        service.requests = 0
        phone.look()
        // The library's two pages and the playlist: no song is sent again.
        assertTrue(service.writes.isEmpty() && service.requests == 3)
    }

    @Test
    fun a11_neverMoreThanAHundredNorOneTwice() = runTest {
        val phone = device()
        val mac = device()
        phone.restart(plain(130, { 1 }, "p"))
        mac.restart(plain(130, { 1 }, "m"))
        repeat(10) { round ->
            phone.play("p${round * 9}", round + 1)
            mac.play("m${round * 7}", round + 2)
            looks(if (round % 2 == 0) phone else mac)
        }
        assertTrue(tracks().size == 100 && tracks().toSet().size == 100)
        looks(phone, mac, phone)
        assertEquals(phone.list, mac.list)
        assertEquals(names(phone).toSet(), tracks().toSet())
    }

    @Test
    fun a11_aSongThatStandsTwiceIsTakenOutOnce() = runTest {
        val (phone, _) = pair()
        change { copy(tracks = tracks + service.track(vid("a"))) }
        phone.look()
        assertEquals(listOf("a", "b", "c"), tracks().sorted())
    }

    // 12

    @Test
    fun a12_thePlaylistIsPrivate() = runTest {
        pair()
        val playlist = service.playlists().values.single()
        assertEquals("My Top 100" to PlaylistPrivacy.PRIVATE, playlist.title to playlist.privacy)
    }

    @Test
    fun a12_aTextThatComesBackChangedCausesNoLoop() = runTest {
        service.keepsText = { it.replace(" ", "  ").trim() + "\n " }
        val (phone, mac) = pair()
        assertEquals(listOf("b 7", "a 5", "c 2"), phone.list)
        assertEquals(phone.list, mac.list)
        service.writes.clear()
        looks(phone, mac, times = 3)
        assertEquals(emptyList(), service.writes)
    }

    @Test
    fun a12_aTextThatIsCutStopsTheWriting() = runTest {
        service.keepsText = { it.dropLast(5) }
        val phone = device()
        phone.play("a", 2)
        phone.look(6)
        // Made, written once more, then nothing for six hours.
        assertEquals(2, service.writes.count { "add" !in it }, "${service.writes}")
        assertEquals(Status.Failed(Problem.NOT_KEPT), phone.status)
        assertEquals(listOf("a 2"), phone.list)
        service.keepsText = { it }
        clock.pass(6 * 3600 + 60)
        phone.look(2)
        assertShared(1, phone)
    }

    // 13

    @Test
    fun a13_aRenamedPlaylistDoesNotSplitTheDevices() = runTest {
        val phone = device()
        val mac = device()
        phone.play("a", 5)
        phone.look(2)
        change { copy(title = "Favourites") }
        mac.play("b", 2)
        looks(mac, phone, times = 5)
        assertEquals(listOf("a 5", "b 2"), phone.list)
        assertEquals(phone.list, mac.list)
    }

    @Test
    fun a13_aPlaylistThatCannotBeOpenedDoesNotStopTheSharing() = runTest {
        service.accounts["google-1"] = mutableMapOf("PLa" to MadeUpService.Playlist("My Top 100", ""))
        service.refusedPlaylists = setOf("PLa")
        val phone = device()
        phone.play("a")
        phone.look(5)
        assertEquals(listOf("a"), tracks())
        assertShared(1, phone)
    }

    // 14, what the real service does

    @Test
    fun a14_officialVideosDoNotHoldTheListsUp() = runTest {
        val phone = device()
        val mac = device()
        service.otherIds = (0 until 11).associate { vid("v$it") to vid("w$it") }
        val videos = (0 until 14).map { "v$it" }
        for (name in videos) mac.play(name, 9)
        for (index in 0 until 68) mac.play("s$index", 3)
        for (index in 0 until 120) phone.play("p$index", 2)
        for (name in listOf("s0", "s1", "v0", "v12")) phone.play(name)
        looks(mac, phone, mac)
        assertEquals(100, mac.list.size)
        assertEquals(phone.list, mac.list)
        assertShared(2, phone)
        assertShared(2, mac)
        looks(phone, mac, times = 8)
        service.writes.clear()
        looks(phone, mac)
        assertEquals(emptyList(), service.writes)
        assertEquals(tracks().size, tracks().toSet().size)
        assertTrue(names(mac).containsAll(videos))
        for (index in 0 until 11) assertTrue("w$index" in tracks())
    }

    @Test
    fun a14_aLookThatBreaksOffInTheSongsHasExchangedTheLists() = runTest {
        var broken = 0
        for (number in 0 until 10) {
            val service = MadeUpService()
            val phone = Device(this, service, clock)
            val mac = Device(this, service, clock)
            mac.play("c", 2)
            mac.look()
            change(service) { copy(tracks = tracks + service.track(vid("c"))) }
            phone.play("a", 5)
            phone.play("b", 3)
            service.requests = 0
            service.writes.clear()
            service.failing = number to MusicAPIError.Network("down")
            phone.look()
            if (service.requests <= number || service.writes.none { " text " in it }) continue
            broken += 1
            assertShared(2, phone, "request $number")
            service.failing = null
            mac.look()
            assertEquals(listOf("a 5", "b 3", "c 2"), mac.list, "request $number")
            phone.look(2)
            mac.look()
            assertEquals(listOf("a", "b", "c"), tracks(service).sorted(), "request $number")
        }
        // Adding and removing.
        assertEquals(2, broken)
    }

    @Test
    fun a14_aTrackNoDeviceKnowsStays() = runTest {
        val (phone, mac) = pair()
        change { copy(tracks = tracks + service.track(vid("hand"))) }
        phone.store.keepOut(vid("b"))
        looks(phone, mac, times = 3)
        assertEquals(listOf("a", "c", "hand"), tracks().sorted())
    }

    // The rest of the shape

    @Test
    fun aSongThePlaylistDoesNotHaveIsAskedFor() = runTest {
        service.refusedSongs = setOf(vid("a"), vid("x"))
        service.unknownSongs = setOf(vid("x"))
        val phone = device()
        val mac = device()
        phone.play("x", 9)
        phone.play("a", 5)
        phone.play("b", 3)
        looks(phone, mac)
        assertEquals(listOf("b"), tracks())
        assertEquals(listOf("a 5", "b 3") to listOf("a", "b"), mac.list to mac.kept)
    }

    @Test
    fun aTextOfALaterVersionStaysAsItIs() = runTest {
        val (phone, _) = pair()
        change { copy(description = description.replace("BoomBoomTop100 1", "BoomBoomTop100 2")) }
        val before = phone.state
        service.writes.clear()
        phone.play("a")
        phone.look()
        assertEquals(emptyList(), service.writes)
        assertEquals(Status.Failed(Problem.NEWER_APP), phone.status)
        assertEquals(before.kept, phone.kept)
    }

    @Test
    fun thePlaylistIndexLeavesTheSharedListOut() = runTest {
        val (phone, _) = pair()
        service.accounts.getValue("google-1")["PLmine"] = MadeUpService.Playlist("Mine", "", tracks = listOf(service.track(vid("c"))))
        val index = PlaylistIndex(DeviceAPI(service, phone.backend))
        index.refresh()
        assertFalse(index.isSaved(vid("a")))
        assertEquals(setOf("PLmine"), index.playlistsHolding(vid("c")))
    }

    @Test
    fun itIsTimeAfterAPlayAFailureOrHalfAnHour() = runTest {
        val phone = device()
        assertTrue(phone.sharing.isDue)
        phone.play("a")
        phone.look()
        assertFalse(phone.sharing.isDue)
        phone.play("a")
        assertTrue(phone.sharing.isDue)
        phone.look()
        clock.pass(30 * 60)
        assertTrue(phone.sharing.isDue)
        service.failing = service.requests to MusicAPIError.Network("down")
        phone.look()
        assertTrue(phone.sharing.isDue)
    }

    /** The app's own part: once started, no page has to ask for a look. */
    @Test
    fun onceStartedItLooksByItself() = runTest {
        val phone = device(null)
        phone.sharing.start()
        phone.play("a", 2)
        phone.backend.signIn("google-1", profile = "default")
        runCurrent()
        assertEquals(listOf("a"), tracks())
        // Nothing more is asked until the clock turns, and then only when there is a reason.
        val asked = service.requests
        phone.sharing.lookSoon()
        advanceTimeBy(9 * 60_000)
        assertEquals(asked, service.requests)
        phone.play("b")
        advanceTimeBy(2 * 60_000)
        assertEquals(listOf("a", "b"), tracks().sorted())
        // Another account without a list and without a history: one look, and no more of them.
        phone.backend.signIn("google-2", profile = "p1")
        runCurrent()
        val other = service.requests
        advanceTimeBy(60_000)
        assertEquals(other, service.requests)
        assertTrue(service.playlists("google-2").isEmpty())
    }
}
