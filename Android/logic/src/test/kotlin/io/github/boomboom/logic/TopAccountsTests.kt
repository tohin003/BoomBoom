package io.github.boomboom.logic

import io.github.boomboom.models.MusicAPIError
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/**
 * My Top 100 belongs to the Google account: up to six devices show one list, and one device keeps every account's own.
 * Tests a to g of the contract, with the names of TopAccountsTests.swift; h is in [SharedTopTextTests].
 */
@OptIn(ExperimentalCoroutinesApi::class)
class TopAccountsTests {
    private val service = MadeUpService()
    private val clock = TestClock()

    private fun TestScope.device(account: String? = "google-1") = Device(this, service, clock, account)
    private val text: String get() = service.ours()?.second?.description.orEmpty()
    private val records: List<TopRecord> get() = SharedTopText.read(text)

    /** 100 songs in the list, half of them on every device, with 30 different counts, and 10 songs kept out that others have. */
    private fun TestScope.fill(index: Int): Device {
        val device = device()
        val listens = (0 until 110).map { song ->
            Listen(
                sharedSong(if (song % 2 == 0) "all$song" else "d${index}s$song"),
                plays = 90 - (song * 7 + index * 11) % 30 * 3, lastPlayed = clock.now - song * 1000L,
            )
        }
        val out = (0 until 10).map { vid("all${(index * 10 + it) * 2}") }.toSet() intersect listens.map { it.id }.toSet()
        device.restart(listens, out)
        return device
    }

    private suspend fun looks(devices: List<Device>, times: Int) = repeat(times) { devices.forEach { it.look() } }

    private fun assertOneList(devices: List<Device>, message: String) {
        for (device in devices) {
            assertEquals(devices[0].list, device.list, message)
            assertEquals(device.list.size, device.kept.size, message)
            assertEquals(device.kept.size, device.kept.toSet().size, message)
        }
        assertTrue(text.length <= 4900, message)
    }

    private suspend fun assertAtRest(devices: List<Device>, message: String) {
        service.writes.clear()
        looks(devices, 2)
        assertEquals(emptyList(), service.writes, message)
    }

    @Test
    fun a_fourDevicesShowOneList() = runTest {
        val devices = (0 until 4).map { fill(it) }
        // Two looks each are not enough for full lists: the last one to join gets its share only after the others have cut.
        looks(devices, 3)
        assertOneList(devices, "four devices")
        assertAtRest(devices, "four devices")
        assertEquals(100, devices[0].list.size)
        assertEquals(4, records.size)
    }

    @Test
    fun b_moreDevicesJoinLaterAndASeventhBreaksNothing() = runTest {
        val devices = (0 until 4).map { fill(it) }.toMutableList()
        looks(devices, 3)
        for (count in 5..6) {
            devices += fill(count - 1)
            devices.last().look()
            looks(devices, 3)
            assertOneList(devices, "$count devices")
            assertEquals(100, devices[0].list.size)
            assertEquals(count, records.size)
            assertAtRest(devices, "$count devices")
            assertTrue(text.length <= 4850, "no room left for another device")
        }
        val oldest = records.last().device
        val seventh = fill(6)
        seventh.look()
        assertEquals(6, records.size)
        assertTrue(records.none { it.device == oldest } && records.any { it.device == seventh.shared.device })
        assertTrue(text.length <= 4900)
        val six = devices.filter { it.shared.device != oldest } + seventh
        looks(six, 3)
        assertOneList(six, "the seventh joined")
    }

    @Test
    fun b_twoDevicesThatJoinAtOnceBothGetIn() = runTest {
        val devices = (0 until 4).map { fill(it) }.toMutableList()
        looks(devices, 3)
        devices += listOf(fill(4), fill(5))
        looks(devices.takeLast(2), 1)
        looks(devices, 4)
        assertOneList(devices, "two at once")
        assertEquals(6, records.size)
    }

    /** Whatever the devices hold, they come to rest with one list. */
    @Test
    fun b_devicesOfAnyKindComeToRest() = runTest {
        for (seed in 0 until 12) {
            service.accounts.clear()
            var state = seed.toULong() + 1uL
            fun random(below: Int): Int {
                state = state * 6_364_136_223_846_793_005uL + 1_442_695_040_888_963_407uL
                return ((state shr 33) % below.toULong()).toInt()
            }
            val devices = (0 until 2 + seed % 5).map {
                val device = device()
                val counts = 1 + random(100)
                val listens = (0 until 200).filter { random(3) > 0 }
                    .map { Listen(sharedSong("s$it"), plays = 1 + random(counts), lastPlayed = clock.now) }
                val out = (0 until random(60)).map { vid("s${random(200)}") }.toSet()
                device.also { it.restart(listens, out) }
            }
            looks(devices, 8)
            assertAtRest(devices, "seed $seed")
            assertTrue(text.length <= 4900)
            val lists = devices.map { SharedTopMerge.list(it.shared.others + it.store.ownRecord(it.shared.others)) }
            assertEquals(1, lists.toSet().size, "seed $seed")
        }
    }

    @Test
    fun c_aNewDeviceShowsTheAccountsList() = runTest {
        val mac = fill(0)
        mac.look()
        service.history = listOf(sharedSong("h"))
        val phone = device()
        phone.sharing.startFromHistory()
        assertTrue(phone.store.listens.isEmpty())
        phone.look()
        // The account has a list: nothing is made up from the history.
        phone.sharing.startFromHistory()
        assertEquals(mac.list, phone.list)
        assertEquals(mac.kept, phone.kept)
        assertTrue(phone.store.listens.isEmpty())
        assertEquals(1, records.size)
    }

    @Test
    fun c_theFirstDeviceOfAnAccountStartsFromItsHistory() = runTest {
        val phone = device()
        phone.look()
        // Nothing in the history is nothing to share: no look follows, or its new status would start the next for ever.
        val asked = service.requests
        phone.sharing.startFromHistory()
        assertEquals(asked, service.requests)
        assertTrue(service.playlists().isEmpty())
        service.history = listOf(sharedSong("h"), sharedSong("i"))
        phone.sharing.startFromHistory()
        assertEquals(listOf("h 1", "i 1"), phone.list)
        assertEquals(1, records.size)
    }

    @Test
    fun d_twoAccountsOnOneDevice() = runTest {
        val phone = device()
        val mac = device()
        phone.play("a", 5)
        phone.store.keepOut(vid("x"))
        mac.play("m", 3)
        looks(listOf(mac, phone), 2)
        val first = phone.state
        assertEquals(listOf("a 5", "m 3"), first.list)

        phone.signIn("google-2", profile = "p1")
        assertTrue(phone.list.isEmpty() && phone.store.keptOut.isEmpty())
        assertEquals(TopSharing.Status.Waiting, phone.status)
        phone.play("b", 2)
        phone.play("a")
        phone.look()
        assertEquals(listOf("b 2", "a 1"), phone.list)
        assertEquals(listOf("b", "a"), phone.kept)
        val other = service.ours("google-2")!!.second
        assertEquals(setOf(vid("a"), vid("b")), other.tracks.map { it.videoId }.toSet())
        assertEquals(
            listOf(listOf(TopRecord.Entry(vid("b"), 2), TopRecord.Entry(vid("a"), 1))),
            SharedTopText.read(other.description).map { it.songs },
        )
        // The first account's songs stay on the phone.
        assertEquals(setOf(vid("a"), vid("m"), vid("b")), phone.onPhone)

        phone.use("default")
        assertEquals(first.copy(items = first.items + vid("b")), phone.state)
        assertAtRest(listOf(phone), "back at the first")
        assertEquals(first.list, phone.list)
        // It holds after the app was closed, for both.
        phone.restart()
        assertEquals(first.list, phone.list)
        phone.use("p1")
        assertEquals(listOf("b 2", "a 1"), phone.list)
        assertEquals(listOf("b", "a"), phone.kept)
        assertEquals(2, phone.downloads.collections.size)
        phone.store.keepsTopDownloaded = false
        assertTrue(phone.downloads.collections.isEmpty() && phone.downloads.items.isEmpty())
    }

    @Test
    fun e_anotherAccountInTheSameProfileAndBack() = anotherAccountInTheSameProfileAndBack(isKnown = true)

    @Test
    fun e_anotherAccountInTheSameProfileAndBackKnownLate() = anotherAccountInTheSameProfileAndBack(isKnown = false)

    /** @param isKnown Whether the handle of each account that signs in is known at once, or only after some plays. */
    private fun anotherAccountInTheSameProfileAndBack(isKnown: Boolean) = runTest {
        val phone = device()
        val mac = device()
        phone.play("a", 5)
        mac.play("m", 3)
        looks(listOf(mac, phone), 2)
        suspend fun signIn(account: String, plays: () -> Unit) {
            if (!isKnown) service.unknownAccounts = setOf(account)
            phone.signIn(account)
            plays()
            if (!isKnown) {
                service.writes.clear()
                phone.look()
                assertTrue(service.writes.isEmpty())
                assertEquals(TopSharing.Status.Failed(TopSharing.Problem.UNREACHABLE), phone.status)
                service.unknownAccounts = emptySet()
            }
            phone.look()
        }

        phone.backend.signOut()
        assertEquals(listOf("a 5", "m 3"), phone.list)
        assertEquals(TopSharing.Status.SignedOut, phone.status)
        // Signed out, the last account's part goes on counting.
        phone.play("a")
        signIn("google-2") { phone.play("b", 2) }
        assertEquals(listOf("b 2"), phone.list)
        assertEquals(listOf("b"), phone.kept)
        assertEquals(listOf(vid("b")), service.ours("google-2")!!.second.tracks.map { it.videoId })

        phone.backend.signOut()
        signIn("google-1") { phone.play("c") }
        assertEquals(listOf("a 6", "m 3", "c 1"), phone.list)
        assertEquals(listOf("a", "m", "c"), phone.kept)
        mac.look()
        assertEquals(phone.list, mac.list)
        assertEquals(2, records.size)
        assertEquals(2, phone.downloads.collections.size)
    }

    @Test
    fun e_anAccountWithoutAHandleNeverHandsItsSongsOn() = runTest {
        service.accountsWithoutHandle = setOf("google-1", "google-2")
        val phone = device()
        phone.play("a", 5)
        phone.look()
        phone.restart()
        assertEquals(listOf("a 5"), phone.list)
        phone.backend.signOut()
        assertEquals(listOf("a 5"), phone.list)
        phone.signIn("google-2")
        phone.look()
        assertTrue(phone.list.isEmpty() && service.playlists("google-2").isEmpty())
    }

    @Test
    fun e_theAccountChangesWhileARequestHangs() = runTest {
        var changed = 0
        for (number in 0 until 8) {
            val service = MadeUpService()
            val phone = Device(this, service, clock)
            val mac = Device(this, service, clock)
            mac.play("m", 4)
            mac.look()
            phone.play("a", 5)
            service.requests = 0
            service.onRequest = { asked ->
                if (asked == number) {
                    phone.backend.signOut()
                    // What the app does at every change of account; the look that hangs is still running.
                    phone.sharing.look()
                    phone.backend.signIn("google-2", profile = "default")
                }
            }
            phone.look()
            service.onRequest = null
            if (phone.backend.activeAccount != "google-2") continue
            changed += 1
            phone.look(2)
            assertTrue(phone.list.isEmpty() && service.playlists("google-2").isEmpty(), "request $number")
            phone.backend.signOut()
            phone.signIn("google-1")
            phone.look()
            assertEquals(listOf("a 5", "m 4"), phone.list, "request $number")
        }
        assertTrue(changed >= 5, "$changed")
    }

    @Test
    fun e_whatWasCountedBeforeAnySignInGoesToTheFirstAccount() = runTest {
        val phone = device(null)
        phone.play("a", 2)
        phone.restart()
        phone.signIn("google-1")
        assertEquals(listOf("a 2"), phone.list)
        phone.signIn("google-2", profile = "p1")
        assertTrue(phone.list.isEmpty())
    }

    private class Before(val listens: List<Listen>, val keptOut: Set<String>)

    /** The version before, on an account with another device: 90 songs counted, 2 kept out, 100 in the list and on the phone. */
    private fun before(phone: Device, shared: Boolean, account: String? = "default"): Before {
        val listens = (0 until 90).map { Listen(sharedSong("s$it"), plays = 200 - it, lastPlayed = clock.now - it * 1000L) }
        val known = SharedTop(
            device = "abcDEF12", tried = 1_700_000_000,
            others = listOf(TopRecord("theOther", 1_700_000_000, (0 until 30).map { TopRecord.Entry(vid("o$it"), 50L - it) }, emptyList())),
            songs = (0 until 30).associate { vid("o$it") to sharedSong("o$it") },
        )
        val text = BoomJson.encodeToString(SharedTop.serializer(), known)
        val named = if (account == null) text else """{"account":"$account",""" + text.drop(1)
        val keptOut = setOf(vid("s3"), vid("s4"))
        val theirs = if (shared) (0 until 12).map { sharedSong("o$it") } else emptyList()
        phone.downloads.sync(
            listens.filter { it.id !in keptOut }.map { it.song } + theirs,
            DownloadCollection("boom.top100", kind = DownloadCollection.Kind.PLAYLIST, title = "My Top 100"),
        )
        phone.restart(listens, keptOut, named.takeIf { shared })
        return Before(listens, keptOut)
    }

    @Test
    fun f_theFileOfTheVersionBeforeLosesNothing() = runTest {
        for (shared in listOf(true, false)) for (signedIn in listOf(true, false)) {
            val phone = device("google-1".takeIf { signedIn })
            val before = before(phone, shared)
            val old = phone.file.resolveSibling("Listening-before-1.1.json")
            // Before the first new write the old file is there, byte for byte. Without an account nothing is written yet.
            assertEquals(signedIn, old.exists())
            val written = (if (signedIn) old else phone.file).readText()
            val onPhone = ((0 until 90).filter { it != 3 && it != 4 }.map { "s$it" } + if (shared) (0 until 12).map { "o$it" } else emptyList())
                .map(::vid).toSet()
            fun assertAll(at: String) {
                val message = "$at, shared $shared, signed in $signedIn"
                assertEquals(before.listens, phone.store.listens, message)
                assertEquals(before.keptOut, phone.store.keptOut, message)
                assertEquals(onPhone, phone.onPhone, message)
                assertEquals(onPhone, phone.kept.map(::vid).toSet(), message)
                assertEquals("boom.top100", phone.store.collectionId, message)
            }
            assertAll("at the first start")
            if (shared) assertEquals("abcDEF12" to 1_700_000_000L, phone.shared.device to phone.shared.tried)
            phone.restart()
            assertAll("at the second start")
            service.failing = service.requests to MusicAPIError.Network("down")
            phone.look()
            service.failing = null
            assertAll("after a look that failed")
            phone.play("s0")
            phone.play("s1")
            assertEquals(written, old.readText())
            assertTrue(""""plays":200""" in written && """"parts"""" !in written)
            phone.restart()
            assertEquals("s0 201", phone.list.first())
            assertEquals(90, phone.store.listens.size)
            // Signing in again finds it all, and another account none of it.
            if (!signedIn) phone.signIn("google-1")
            assertEquals("s0 201", phone.list.first())
            phone.signIn("google-2", profile = "p1")
            assertTrue(phone.list.isEmpty())
            assertEquals(onPhone, phone.onPhone)
        }
    }

    /** A field this version cannot do without would make it a new device, and its own old record would count twice. */
    @Test
    fun f_theDeviceStaysTheSameOne() = runTest {
        val phone = device()
        phone.restart(
            listOf(Listen(sharedSong("a"), 5, clock.now)), setOf(vid("x")),
            """{"device":"abcDEF12","tried":1766430000,"account":"default","playlist":{"id":"PLold","wasSeen":true,"missed":0},
            "ours":["PLold"],"others":[],"songs":{},"adds":{},"asked":{},"wrote":{"abcDEF12":1766430000},"unkept":0}""",
        )
        assertEquals("abcDEF12", phone.shared.device)
        assertEquals("PLold", phone.shared.playlist?.id)
        val written = SharedTopText.write(
            listOf(TopRecord("abcDEF12", 1_766_430_000, listOf(TopRecord.Entry(vid("a"), 5)), emptyList())),
        )
        service.accounts["google-1"] = mutableMapOf("PLold" to MadeUpService.Playlist("My Top 100", written))
        phone.look()
        assertEquals(listOf("a 5"), phone.list)
        assertEquals(setOf(vid("x")), phone.store.keptOut)
        assertEquals(written, text)
    }

    @Test
    fun f_theOldListGoesToTheAccountItWasSharedWith() = runTest {
        val phone = device("google-2")
        phone.backend.signIn("google-1", profile = "p1")
        before(phone, shared = true, account = "default")
        phone.session.refreshAccount()
        assertTrue(phone.list.isEmpty())
        assertEquals(100, phone.downloads.items.size)
        phone.use("default")
        assertEquals(100, phone.list.size)
        assertEquals("s0 200", phone.list.first())
        assertEquals(100, phone.kept.size)
    }

    @Test
    fun f_recordsOfAnAccountThatIsGoneAreNotWrittenToTheNextOne() = runTest {
        val phone = device("google-2")
        before(phone, shared = true, account = null)
        phone.look()
        assertEquals(88, phone.list.size)
        assertEquals("s0 200", phone.list.first())
        assertFalse("o0 50" in phone.list || "o0--" in service.ours("google-2")!!.second.description)
    }

    @Test
    fun g_theFortyFirstSongStaysOutAndAFailedLookChangesNothing() = runTest {
        val phone = device()
        val mac = device()
        mac.restart((0 until 100).map { Listen(sharedSong("s$it"), plays = 300 - it / 2, lastPlayed = clock.now) })
        looks(listOf(mac, phone), 1)
        assertEquals(100, phone.kept.size)
        val out = (0 until 41).map { vid("s$it") }.toSet()
        phone.store.removeDownloads(out)
        looks(listOf(phone, mac), 2)
        assertEquals(emptySet(), phone.kept.map(::vid).toSet() intersect out)
        assertEquals(59, phone.kept.size)
        assertEquals(40, records.first { it.device == phone.shared.device }.out.size)

        var broken = 0
        for (number in 0 until 6) {
            mac.play("n$number", 400)
            mac.look()
            val before = phone.state
            service.failing = service.requests + number to MusicAPIError.Network("down")
            phone.look()
            service.failing = null
            // Up to and including the writing of the text a failure changes nothing.
            if (phone.shared.problem != null) {
                broken += 1
                assertEquals(before, phone.state, "request $number")
            }
            phone.look()
            assertTrue("n$number 400" in phone.list, "request $number")
        }
        assertTrue(broken >= 4, "$broken")
    }

    /** A song that is kept out is cut from the others' records first. Its mark stays all the same, or it would come back. */
    @Test
    fun g_aSongKeptOutStaysOutWhenTheOthersCutIt() = runTest {
        val phone = device()
        val mac = device()
        // Too long for one record, so that the other has to cut three songs.
        mac.restart((0 until 100).map { Listen(sharedSong("s$it"), plays = 300 - it, lastPlayed = clock.now) })
        looks(listOf(mac, phone), 1)
        phone.store.removeDownloads((0 until 10).map { vid("s$it") }.toSet())
        looks(listOf(phone, mac), 2)
        assertAtRest(listOf(phone, mac), "kept out")
        assertEquals(phone.list, mac.list)
        assertEquals(90 to "s10 290", mac.list.size to mac.list.first())
        // Let in again here, it is in again on both.
        phone.downloads.download(sharedSong("s9"))
        looks(listOf(phone, mac), 3)
        assertEquals("s9 291", mac.list.first())
        assertEquals(mac.list, phone.list)
    }
}
