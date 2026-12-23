package io.github.boomboom.logic

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import java.io.File
import java.io.IOException
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

private const val SHA = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
private const val APK = "https://github.com/someone/BoomBoom/releases/download/android-v1.3/BoomBoom.apk"

/** The releases list with one Android entry; [change] replaces the raw JSON of single fields (null leaves one out). */
private fun list(vararg change: Pair<String, String?>): ByteArray {
    val fields = linkedMapOf<String, String?>(
        "version" to "\"1.3\"", "build" to "4", "date" to "\"2026-12-24\"", "url" to "\"$APK\"", "sha256" to "\"$SHA\"",
        "size" to "24000000", "page" to "\"https://getboomboom.vercel.app/#android\"", "notes" to "[\"Songs start sooner\"]",
    )
    fields.putAll(change)
    val entry = fields.filterValues { it != null }.entries.joinToString(",") { "\"${it.key}\":${it.value}" }
    return """{"android":{$entry},"mac":{"build":9}}""".toByteArray()
}

class UpdateFeedTests {
    @Test
    fun `an entry as agreed is read whole`() {
        assertEquals(UpdateRelease("1.3", 4, APK, SHA, 24_000_000, listOf("Songs start sooner")), UpdateFeed.read(list()))
        assertEquals(SHA, UpdateFeed.read(list("sha256" to "\"${SHA.uppercase()}\""))?.sha256)
        assertNotNull(UpdateFeed.read(list("url" to "\"https://getboomboom.vercel.app/BoomBoom.apk\"")))
    }

    @Test
    fun `an answer that is not the agreed list is no update`() {
        val answers = listOf(
            "", "null", "[]", "\"android\"", "<html>404</html>", "{", "{}", """{"mac":{"build":9}}""", """{"android":null}""",
            """{"android":[]}""", """{"android":"1.3"}""", "[".repeat(60_000), """{"a":""".repeat(10_000),
        )
        for (answer in answers) assertNull(UpdateFeed.read(answer.toByteArray()), answer.take(40))
        assertNull(UpdateFeed.read(byteArrayOf(0, -1, -2, 7)))
    }

    @Test
    fun `every field has to be there with its own type`() {
        for (field in listOf("version", "build", "date", "url", "sha256", "size", "page", "notes")) {
            for (wrong in listOf(null, "null", "true", "{}", "\"\"".takeIf { field != "date" } ?: "7", "-3", "1.5")) {
                assertNull(UpdateFeed.read(list(field to wrong)), "$field = $wrong")
            }
        }
        for (field in listOf("build", "size")) {
            for (wrong in listOf("0", "\"4\"", "4.0", "4e0", "99999999999999999999")) {
                assertNull(UpdateFeed.read(list(field to wrong)), "$field = $wrong")
            }
        }
        assertNull(UpdateFeed.read(list("notes" to "[\"a\",1]")))
        assertNull(UpdateFeed.read(list("sha256" to "\"${SHA.dropLast(1)}\"")))
        assertNull(UpdateFeed.read(list("sha256" to "\"${SHA.dropLast(1)}g\"")))
        assertNull(UpdateFeed.read(list("sha256" to "\"${SHA}0\"")))
    }

    @Test
    fun `only the two hosts, over https, and nothing beside the host`() {
        val refused = listOf(
            "http://github.com/a.apk", "https://github.com.evil.com/a.apk", "https://evilgithub.com/a.apk", "https://www.github.com/a.apk",
            "https://github.com@evil.com/a.apk", "https://me@github.com/a.apk", "https://github.com:8443/a.apk", "https://github.com:/a.apk",
            "https://evil.com/github.com", "https://evil.com\\\\@github.com/a.apk", "https:github.com/a.apk", "//github.com/a.apk",
            "file:///sdcard/a.apk", "https://objects.githubusercontent.com/a.apk", "http://10.0.2.2:8000/a.apk", "javascript:alert(1)",
        )
        for (address in refused) {
            assertNull(UpdateFeed.read(list("url" to "\"$address\"")), address)
            assertNull(UpdateFeed.read(list("page" to "\"$address\"")), address)
        }
    }

    @Test
    fun `an answer of more than 64 KB is not read`() {
        val room = UpdateFeed.MAX_BYTES - list("notes" to "[\"\"]").size
        assertNotNull(UpdateFeed.read(list("notes" to "[\"${"a".repeat(room)}\"]")))
        assertNull(UpdateFeed.read(list("notes" to "[\"${"a".repeat(room + 1)}\"]")))
    }
}

@OptIn(ExperimentalCoroutinesApi::class)
class UpdateStoreTests {
    private class FakeSource : UpdateSource {
        /** Null: no connection. */
        var answer: ByteArray? = list()
        var looks = 0
        var downloads = 0
        var stopped = 0
        var file: File? = null
        var end = CompletableDeferred<UpdateDownload>()

        override suspend fun feed(): ByteArray {
            looks += 1
            return answer ?: throw IOException("no connection")
        }

        override suspend fun kept(release: UpdateRelease): File? = file

        override fun download(release: UpdateRelease): Flow<UpdateDownload> = flow {
            downloads += 1
            try {
                emit(UpdateDownload.Downloading(0.5f))
                emit(end.await())
            } catch (cancelled: kotlinx.coroutines.CancellationException) {
                stopped += 1
                throw cancelled
            }
        }
    }

    private val source = FakeSource()
    private val storage = InMemoryKeyValueStore()
    private val file = File.createTempFile("BoomBoom", ".apk").apply { deleteOnExit() }

    private fun TestScope.store(ownBuild: Long = 3) =
        UpdateStore(ownBuild, source, storage, backgroundScope, time = Clock { testScheduler.currentTime })

    private fun TestScope.wait(ms: Long) {
        advanceTimeBy(ms)
        runCurrent()
    }

    @Test
    fun `looks ten seconds after the start and then every six hours`() = runTest {
        source.answer = list("build" to "3")
        store().start()
        wait(9_999)
        assertEquals(0, source.looks)
        wait(1)
        assertEquals(1, source.looks)
        wait(UpdateStore.EVERY_MS - 1)
        assertEquals(1, source.looks)
        wait(1)
        assertEquals(2, source.looks)
        wait(UpdateStore.EVERY_MS)
        assertEquals(3, source.looks)
    }

    @Test
    fun `without a network at the start the next look finds the update, and there is no hammering`() = runTest {
        source.answer = null
        val store = store()
        store.start()
        wait(UpdateStore.EVERY_MS - 1)
        assertEquals(1, source.looks)
        assertEquals(UpdateStore.State(), store.state.value)
        source.answer = list()
        wait(10_001)
        assertTrue(store.state.value.isAsking)
    }

    @Test
    fun `coming to the front looks again only when six hours have passed`() = runTest {
        var now = 0L
        source.answer = list("build" to "3")
        val store = UpdateStore(3, source, storage, backgroundScope, time = Clock { now })
        store.lookIfDue()
        runCurrent()
        assertEquals(0, source.looks)
        store.check()
        runCurrent()
        now = UpdateStore.EVERY_MS - 1
        store.lookIfDue()
        runCurrent()
        assertEquals(1, source.looks)
        // The phone slept: the clock went on, the timer did not.
        now = UpdateStore.EVERY_MS
        store.lookIfDue()
        runCurrent()
        assertEquals(2, source.looks)
    }

    @Test
    fun `only a greater build is an update`() = runTest {
        for ((own, isNewer) in listOf(3L to true, 4L to false, 5L to false)) {
            val store = store(own)
            store.check()
            runCurrent()
            assertEquals(isNewer, store.state.value.isAsking)
            assertEquals(if (isNewer) UpdateLook.Available(UpdateFeed.read(list())!!) else UpdateLook.UpToDate, store.state.value.look)
        }
    }

    @Test
    fun `a look by hand speaks and the app's own looks are silent`() = runTest {
        val store = store()
        for ((answer, spoken) in listOf(list("build" to "3") to UpdateLook.UpToDate, null to UpdateLook.Failed, "{}".toByteArray() to UpdateLook.Failed)) {
            source.answer = answer
            val quiet = store()
            quiet.start(0)
            runCurrent()
            assertEquals(UpdateStore.State(), quiet.state.value)
            store.check()
            runCurrent()
            assertEquals(UpdateStore.State(spoken), store.state.value)
        }
    }

    @Test
    fun `a press during the app's own look makes the answer the listener's, with one request`() = runTest {
        val gate = CompletableDeferred<Unit>()
        var requests = 0
        val slow = object : UpdateSource by source {
            override suspend fun feed(): ByteArray {
                requests += 1
                gate.await()
                throw IOException()
            }
        }
        val store = UpdateStore(3, slow, storage, backgroundScope, time = Clock { testScheduler.currentTime })
        store.start(0)
        runCurrent()
        assertEquals(UpdateLook.Checking(byHand = false, known = null), store.state.value.look)
        store.check()
        store.check()
        gate.complete(Unit)
        runCurrent()
        assertEquals(UpdateLook.Failed, store.state.value.look)
        assertEquals(1, requests)
    }

    @Test
    fun `Later keeps quiet about that build for a day, also after a new start`() = runTest {
        val first = store()
        first.start()
        wait(10_000)
        assertTrue(first.state.value.isAsking)
        first.later()
        assertFalse(first.state.value.isAsking)
        assertNotNull(first.state.value.release, "Settings keeps showing it")

        val second = store()
        second.start()
        wait(UpdateStore.LATER_MS - 1)
        assertFalse(second.state.value.isAsking)
        assertNotNull(second.state.value.release)
        wait(UpdateStore.EVERY_MS)
        assertTrue(second.state.value.isAsking)
    }

    @Test
    fun `Later is about one build, and a look by hand still shows it`() = runTest {
        val store = store()
        store.start(0)
        runCurrent()
        store.later()
        store.check()
        runCurrent()
        assertTrue(store.state.value.isAsking)
        store.later()
        source.answer = list("build" to "5", "version" to "\"1.4\"")
        wait(UpdateStore.EVERY_MS)
        assertTrue(store.state.value.isAsking)
        assertEquals("1.4", store.state.value.release?.version)
    }

    @Test
    fun `a look that learns nothing leaves the update on offer`() = runTest {
        val store = store()
        store.check()
        runCurrent()
        val offered = store.state.value
        source.answer = null
        store.check()
        runCurrent()
        assertEquals(offered, store.state.value)
    }

    @Test
    fun `a version taken back is offered no longer`() = runTest {
        val store = store()
        store.check()
        runCurrent()
        store.download()
        runCurrent()
        source.answer = list("build" to "3")
        store.check()
        runCurrent()
        assertEquals(UpdateStore.State(UpdateLook.UpToDate), store.state.value)
        assertEquals(1, source.stopped)
    }

    @Test
    fun `a second press while downloading starts no second download`() = runTest {
        val store = store()
        store.check()
        runCurrent()
        store.download()
        store.download()
        runCurrent()
        store.download()
        runCurrent()
        assertEquals(1, source.downloads)
        assertEquals(UpdateDownload.Downloading(0.5f), store.state.value.download)
        source.end.complete(UpdateDownload.Ready(file))
        runCurrent()
        store.download()
        runCurrent()
        assertEquals(1, source.downloads)
        assertEquals(file, store.fileToInstall())
    }

    @Test
    fun `a look during the download does not disturb it`() = runTest {
        val store = store()
        store.check()
        runCurrent()
        store.download()
        runCurrent()
        store.check()
        runCurrent()
        assertEquals(UpdateDownload.Downloading(0.5f), store.state.value.download)
        assertEquals(0, source.stopped)
    }

    @Test
    fun `cancel stops the download and Download is there again`() = runTest {
        val store = store()
        store.check()
        runCurrent()
        store.download()
        runCurrent()
        store.cancelDownload()
        runCurrent()
        assertEquals(1, source.stopped)
        assertEquals(UpdateDownload.None, store.state.value.download)
        assertTrue(store.state.value.isAsking)
        store.download()
        runCurrent()
        assertEquals(2, source.downloads)
    }

    @Test
    fun `put aside while it downloads, the question comes back with the finished file`() = runTest {
        val store = store()
        store.check()
        runCurrent()
        store.download()
        store.later()
        runCurrent()
        assertFalse(store.state.value.isAsking)
        source.end.complete(UpdateDownload.Ready(file))
        runCurrent()
        assertTrue(store.state.value.isAsking)
    }

    @Test
    fun `a failed download can be tried again`() = runTest {
        val store = store()
        store.check()
        runCurrent()
        source.end.complete(UpdateDownload.Failed(UpdateDownload.Reason.CONNECTION))
        store.download()
        runCurrent()
        assertIs<UpdateDownload.Failed>(store.state.value.download)
        source.end = CompletableDeferred(UpdateDownload.Ready(file))
        store.download()
        runCurrent()
        assertEquals(UpdateDownload.Ready(file), store.state.value.download)
    }

    @Test
    fun `a file from before the app was ended is not downloaded again`() = runTest {
        source.file = file
        val store = store()
        store.start()
        wait(10_000)
        assertEquals(UpdateDownload.Ready(file), store.state.value.download)
        assertTrue(store.state.value.isAsking)
        assertEquals(0, source.downloads)
    }

    @Test
    fun `a file the phone has cleared away is to be downloaded again`() = runTest {
        source.file = File("/nowhere/BoomBoom-4.apk")
        val store = store()
        store.check()
        runCurrent()
        assertNull(store.fileToInstall())
        assertEquals(UpdateDownload.None, store.state.value.download)
    }
}
