package io.github.boomboom.runtime

import io.github.boomboom.logic.UpdateDownload
import io.github.boomboom.logic.UpdateDownload.Reason
import io.github.boomboom.logic.UpdateFeed
import io.github.boomboom.logic.UpdateRelease
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.last
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.nio.file.Files
import java.security.MessageDigest

/** The update's requests and its file, against answers made up here: no test asks a real address. */
class UpdateNetworkTest {
    private class Answer(val status: Int = 200, val location: String? = null, val body: () -> InputStream = { ByteArrayInputStream(ByteArray(0)) })

    private class FakeConnection(url: URL, private val answer: Answer) : HttpURLConnection(url) {
        override fun connect() = Unit
        override fun disconnect() = Unit
        override fun usingProxy() = false
        override fun getResponseCode() = answer.status
        override fun getHeaderField(name: String?) = answer.location.takeIf { name == "Location" }
        override fun getInputStream(): InputStream = answer.body()
        fun sent(): Map<String, List<String>> = requestProperties
    }

    private val folder = Files.createTempDirectory("updates").toFile()
    private val answers = HashMap<String, Answer>()
    private val opened = ArrayList<FakeConnection>()
    private val content = ByteArray(300_000) { (it * 7).toByte() }
    private val release = UpdateRelease(
        "1.3", 4, "https://github.com/someone/BoomBoom/releases/download/android-v1.3/BoomBoom.apk", hash(content),
        content.size.toLong(), listOf("Better"),
    )
    private val network = UpdateNetwork(folder, ownBuild = 3) { url ->
        FakeConnection(url, answers[url.toString()] ?: throw IOException("no answer for $url")).also { opened.add(it) }
    }

    @After
    fun clear() {
        folder.deleteRecursively()
    }

    private fun hash(bytes: ByteArray) =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    private fun serve(bytes: ByteArray) = Answer { ByteArrayInputStream(bytes) }

    private fun outcome(of: UpdateRelease = release): UpdateDownload = runBlocking { network.download(of).last() }

    private fun assertRefused(reason: Reason, of: UpdateRelease = release) {
        assertEquals(UpdateDownload.Failed(reason), outcome(of))
        assertEquals("nothing of it is kept", emptyList<String>(), folder.list()!!.toList())
    }

    @Test
    fun theFileIsFollowedToGitHubsStoreAndCheckedBeforeItGetsItsName() = runBlocking {
        answers[release.url] = Answer(302, "https://release-assets.githubusercontent.com/some/file?sig=1")
        answers["https://release-assets.githubusercontent.com/some/file?sig=1"] = serve(content)
        val steps = network.download(release).toList()
        val file = (steps.last() as UpdateDownload.Ready).file
        assertArrayEquals(content, file.readBytes())
        assertEquals(listOf(file.name), folder.list()!!.toList())
        assertEquals(file, network.kept(release))
        for (connection in opened) {
            assertFalse("redirects are looked at one by one", connection.instanceFollowRedirects)
            assertEquals(mapOf("User-Agent" to listOf("BoomBoom"), "Accept-Encoding" to listOf("identity")), connection.sent())
        }
    }

    @Test
    fun aFileThatIsNotThePromisedOneIsThrownAway() {
        answers[release.url] = serve(content.copyOf().also { it[5] = 0 })
        assertRefused(Reason.REFUSED)
    }

    @Test
    fun aFileLongerThanPromisedIsStoppedAtOnce() {
        var read = 0L
        answers[release.url] = Answer {
            object : InputStream() {
                override fun read(): Int = 0
                override fun read(bytes: ByteArray, from: Int, length: Int): Int = length.also { read += it }
            }
        }
        assertRefused(Reason.REFUSED)
        assertTrue("read $read bytes of an endless answer", read < content.size + 100_000)
    }

    @Test
    fun aFileThatBreaksOffIsAFailedConnection() {
        answers[release.url] = serve(content.copyOf(1000))
        assertRefused(Reason.CONNECTION)
    }

    @Test
    fun aMissingFileOrNoNetworkIsAFailedConnection() {
        assertRefused(Reason.CONNECTION)
        answers[release.url] = Answer(404)
        assertRefused(Reason.CONNECTION)
    }

    @Test
    fun redirectsToOtherPlacesAreNotFollowed() {
        for (address in listOf(
            "http://github.com/file", "https://example.com/file", "https://githubusercontent.com.example.com/file",
            "https://evilgithubusercontent.com/file", "https://github.com:8443/file", "https://user@github.com/file", "file:///etc/hosts",
        )) {
            answers[release.url] = Answer(302, address)
            opened.clear()
            assertRefused(Reason.REFUSED)
            assertEquals(address, 1, opened.size)
        }
    }

    @Test
    fun redirectsEndAfterFive() {
        fun chain(length: Int) {
            answers.clear()
            var from = release.url
            for (step in 1..length) {
                val to = "https://github.com/step$step"
                answers[from] = Answer(302, to)
                from = to
            }
            answers[from] = serve(content)
        }
        chain(6)
        assertRefused(Reason.REFUSED)
        chain(5)
        assertTrue(outcome() is UpdateDownload.Ready)
    }

    @Test
    fun aCancelledDownloadLeavesNothingBehind() = runBlocking {
        var isReading = false
        answers[release.url] = Answer {
            object : InputStream() {
                override fun read(): Int = 0
                override fun read(bytes: ByteArray, from: Int, length: Int): Int {
                    isReading = true
                    Thread.sleep(20)
                    return 1
                }
            }
        }
        val job = launch(Dispatchers.Default) { network.download(release).collect {} }
        while (!isReading) Thread.sleep(5)
        job.cancelAndJoin()
        assertEquals(emptyList<String>(), folder.list()!!.toList())
    }

    @Test
    fun aKeptFileThatChangedIsNotOffered() = runBlocking {
        File(folder, "BoomBoom-4.apk").writeBytes(content.copyOf().also { it[0] = 1 })
        assertNull(network.kept(release))
        assertFalse(File(folder, "BoomBoom-4.apk").exists())
    }

    @Test
    fun tidyingKeepsOnlyAWholeNewerVersion() {
        for (name in listOf("BoomBoom-3.apk", "BoomBoom-4.apk", "BoomBoom123.part")) File(folder, name).writeText("x")
        network.tidy()
        assertEquals(listOf("BoomBoom-4.apk"), folder.list()!!.toList())
    }

    @Test
    fun theListIsReadOnlyWithAStatusOf200AndNeverWithoutAnEnd() = runBlocking {
        val feed = "https://getboomboom.vercel.app/releases.json"
        answers[feed] = serve("{}".toByteArray())
        assertEquals("{}", network.feed().decodeToString())
        for (status in listOf(204, 302, 404, 500)) {
            answers[feed] = Answer(status, release.url)
            assertThrows(IOException::class.java) { runBlocking { network.feed() } }
        }
        answers[feed] = serve(ByteArray(10_000_000))
        assertTrue(network.feed().size in UpdateFeed.MAX_BYTES + 1..UpdateFeed.MAX_BYTES + 100)
    }
}
