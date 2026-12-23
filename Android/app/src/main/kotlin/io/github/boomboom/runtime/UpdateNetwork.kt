package io.github.boomboom.runtime

import io.github.boomboom.logic.UpdateAddresses
import io.github.boomboom.logic.UpdateDownload
import io.github.boomboom.logic.UpdateFeed
import io.github.boomboom.logic.UpdateRelease
import io.github.boomboom.logic.UpdateSource
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.FlowCollector
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URI
import java.net.URISyntaxException
import java.net.URL
import java.security.MessageDigest

/**
 * Fetches the releases list and a new version's file. The requests carry nothing about the listener or the phone. A
 * file gets its name in [folder] only once its size and SHA-256 are the promised ones, so whatever stands there under
 * that name is whole.
 */
class UpdateNetwork(
    private val folder: File,
    private val ownBuild: Long,
    private val addresses: UpdateAddresses = UpdateAddresses(),
    private val io: CoroutineDispatcher = Dispatchers.IO,
    private val open: (URL) -> HttpURLConnection = { it.openConnection() as HttpURLConnection },
) : UpdateSource {
    private class Stopped(val reason: UpdateDownload.Reason) : Exception()

    override suspend fun feed(): ByteArray = withContext(io) {
        val connection = connect(URI(addresses.feed))
        try {
            if (connection.responseCode != HttpURLConnection.HTTP_OK) throw IOException("status ${connection.responseCode}")
            // One byte more than allowed is enough to be refused as too long.
            connection.inputStream.use { it.readAtMost(UpdateFeed.MAX_BYTES + 1) }
        } finally {
            connection.disconnect()
        }
    }

    override suspend fun kept(release: UpdateRelease): File? = withContext(io) {
        val file = file(release)
        when {
            !file.exists() -> null
            file.length() == release.size && sha256(file) == release.sha256 -> file
            else -> {
                file.delete()
                null
            }
        }
    }

    override fun download(release: UpdateRelease): Flow<UpdateDownload> = flow {
        val end = try {
            UpdateDownload.Ready(fetch(release))
        } catch (stopped: Stopped) {
            UpdateDownload.Failed(stopped.reason)
        } catch (failure: IOException) {
            UpdateDownload.Failed(UpdateDownload.Reason.CONNECTION)
        }
        emit(end)
    }.conflate().flowOn(io)

    /** Clears away what earlier runs left: broken-off downloads, and versions that are no longer newer than this one. */
    fun tidy() {
        folder.listFiles()?.forEach { file ->
            val build = FILE_NAME.matchEntire(file.name)?.groupValues?.get(1)?.toLongOrNull()
            if (build == null || build <= ownBuild) file.delete()
        }
    }

    private fun file(release: UpdateRelease) = File(folder, "BoomBoom-${release.build}.apk")

    private suspend fun FlowCollector<UpdateDownload>.fetch(release: UpdateRelease): File {
        val part = storing {
            folder.mkdirs()
            File.createTempFile("BoomBoom", ".part", folder)
        }
        try {
            val connection = follow(release.url)
            try {
                val digest = MessageDigest.getInstance("SHA-256")
                var total = 0L
                var shown = 0L
                val output = storing { part.outputStream() }
                output.use {
                    connection.inputStream.use { input ->
                        val buffer = ByteArray(64 * 1024)
                        while (true) {
                            currentCoroutineContext().ensureActive()
                            val count = input.read(buffer)
                            if (count < 0) break
                            total += count
                            if (total > release.size) throw Stopped(UpdateDownload.Reason.REFUSED)
                            storing { output.write(buffer, 0, count) }
                            digest.update(buffer, 0, count)
                            val percent = total * 100 / release.size
                            if (percent > shown) {
                                shown = percent
                                emit(UpdateDownload.Downloading(percent / 100f))
                            }
                        }
                    }
                }
                if (total < release.size) throw Stopped(UpdateDownload.Reason.CONNECTION)
                if (digest.digest().toHex() != release.sha256) throw Stopped(UpdateDownload.Reason.REFUSED)
            } finally {
                connection.disconnect()
            }
            val whole = file(release)
            if (!part.renameTo(whole)) throw Stopped(UpdateDownload.Reason.STORAGE)
            return whole
        } finally {
            part.delete()
        }
    }

    /** Opens [address], following redirects by hand so that each step's address is looked at first. */
    private fun follow(address: String): HttpURLConnection {
        var uri = address(address)
        if (!addresses.allows(uri)) throw Stopped(UpdateDownload.Reason.REFUSED)
        repeat(MAX_REDIRECTS + 1) {
            val connection = connect(uri)
            var isWanted = false
            try {
                when (connection.responseCode) {
                    HttpURLConnection.HTTP_OK -> {
                        isWanted = true
                        return connection
                    }
                    301, 302, 303, 307, 308 -> {
                        uri = uri.resolve(address(connection.getHeaderField("Location") ?: throw IOException("redirect to nowhere")))
                        if (!addresses.allowsRedirect(uri)) throw Stopped(UpdateDownload.Reason.REFUSED)
                    }
                    else -> throw IOException("status ${connection.responseCode}")
                }
            } finally {
                if (!isWanted) connection.disconnect()
            }
        }
        throw Stopped(UpdateDownload.Reason.REFUSED)
    }

    private fun address(text: String): URI = try {
        URI(text)
    } catch (malformed: URISyntaxException) {
        throw Stopped(UpdateDownload.Reason.REFUSED)
    }

    private fun connect(uri: URI): HttpURLConnection = open(uri.toURL()).apply {
        instanceFollowRedirects = false
        useCaches = false
        connectTimeout = TIMEOUT_MS
        readTimeout = TIMEOUT_MS
        // Android's own words here would name the phone's model.
        setRequestProperty("User-Agent", "BoomBoom")
        // The promised size is that of the file as it stands.
        setRequestProperty("Accept-Encoding", "identity")
    }

    private inline fun <T> storing(work: () -> T): T = try {
        work()
    } catch (failure: IOException) {
        throw Stopped(UpdateDownload.Reason.STORAGE)
    }

    private fun InputStream.readAtMost(limit: Int): ByteArray {
        val bytes = ByteArray(limit)
        var held = 0
        while (held < limit) {
            val count = read(bytes, held, limit - held)
            if (count < 0) break
            held += count
        }
        return bytes.copyOf(held)
    }

    private fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                digest.update(buffer, 0, count)
            }
        }
        return digest.digest().toHex()
    }

    private fun ByteArray.toHex(): String = joinToString("") { "%02x".format(it) }

    private companion object {
        const val MAX_REDIRECTS = 5
        const val TIMEOUT_MS = 15_000
        val FILE_NAME = Regex("BoomBoom-([0-9]+)\\.apk")
    }
}
