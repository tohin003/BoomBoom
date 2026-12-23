package io.github.boomboom.logic

import kotlinx.serialization.Serializable

/** One device's own "My Top 100", as it is written into the description of the account's playlist. */
@Serializable
data class TopRecord(
    /** Random letters and digits; says nothing about the device or its owner. */
    val device: String,
    /** Seconds since 1970 of the last change, always rising. */
    val version: Long,
    /** Most played first, and among equals the most recently played first. */
    val songs: List<Entry>,
    /** Songs kept out of the list on every device. */
    val out: List<String>,
) {
    @Serializable
    data class Entry(val id: String, val plays: Long)

    val isEmpty: Boolean get() = songs.isEmpty() && out.isEmpty()

    internal fun hasSameContent(other: TopRecord): Boolean = songs == other.songs && out == other.out

    /**
     * `device k3J9xQ2a 1766430000 0=<ids> 12=<ids> 7=<id> sum 9f3a01bc`. Ids are 11 characters each, so they need
     * nothing between them. No character that a service turns into a link.
     */
    internal val text: String
        get() {
            val words = mutableListOf("device", device, version.toString())
            if (out.isNotEmpty()) words += "0=" + out.joinToString("")
            var index = 0
            while (index < songs.size) {
                val plays = songs[index].plays
                val group = songs.subList(index, songs.size).takeWhile { it.plays == plays }
                words += "$plays=" + group.joinToString("") { it.id }
                index += group.size
            }
            return (words + "sum" + checksum(words)).joinToString(" ")
        }

    /**
     * This record in at most [limit] characters. First go the songs that are not in [list], the fewest plays first, then
     * songs from the end of [list]; kept-out songs only when there is no room for one song.
     *
     * @param list The devices' list with this record in full. Empty: songs go from the end.
     */
    internal fun cut(limit: Int, list: List<Entry> = emptyList()): TopRecord {
        val songs = songs.take(MAX_SONGS)
        val out = out.take(MAX_OUT).toMutableList()
        // Counted with the version it is written with, so that the list made from it before is the one written.
        var length = copy(songs = songs, out = out).text.length + maxOf(0, VERSION_LENGTH - version.toString().length)
        val place = list.withIndex().associate { (index, entry) -> entry.id to index }
        val group = songs.groupingBy { it.plays }.eachCount().toMutableMap()
        val gone = mutableSetOf<String>()
        val order = songs.withIndex().sortedWith(
            compareByDescending<IndexedValue<Entry>> { place[it.value.id] ?: Int.MAX_VALUE }.thenByDescending { it.index },
        )
        for ((_, song) in order) {
            if (length <= limit) break
            gone += song.id
            val left = group.getValue(song.plays) - 1
            group[song.plays] = left
            length -= ID_LENGTH + if (left == 0) " ${song.plays}=".length else 0
        }
        while (length > limit && out.isNotEmpty()) {
            out.removeAt(out.lastIndex)
            length -= ID_LENGTH + if (out.isEmpty()) " 0=".length else 0
        }
        return copy(songs = songs.filter { it.id !in gone }, out = out.toList())
    }

    internal companion object {
        const val MAX_SONGS = 100
        const val MAX_OUT = 40
        const val MAX_LENGTH = 1600

        /** Keeps sums of plays, and the version after the newest one, far from overflowing. */
        const val MAX_PLAYS = 1_000_000_000L
        private const val MAX_VERSION = 1_000_000_000_000L
        private const val ID_LENGTH = 11

        /** The digits of the seconds since 1970. */
        private const val VERSION_LENGTH = 10

        /** Reads one record's words back, from "device" to its checksum. Null unless all of them are as they were written. */
        fun read(words: List<String>): TopRecord? {
            if (words.size < 5 || words[0] != "device" || words[words.size - 2] != "sum") return null
            if (words.last() != checksum(words.dropLast(2))) return null
            if (words[1].length !in 1..16 || !words[1].all(::isLetterOrDigit)) return null
            val version = number(words[2])?.takeIf { it in 0..MAX_VERSION } ?: return null
            val songs = mutableListOf<Entry>()
            val out = mutableListOf<String>()
            val seen = mutableSetOf<String>()
            for (word in words.subList(3, words.size - 2)) {
                val equals = word.indexOf('=')
                if (equals < 0) return null
                val plays = number(word.take(equals))?.takeIf { it in 0..MAX_PLAYS } ?: return null
                val ids = ids(word.drop(equals + 1)) ?: return null
                if (!ids.all(seen::add)) return null
                if (plays == 0L) out += ids else songs += ids.map { Entry(it, plays) }
            }
            if (songs.size > MAX_SONGS || out.size > MAX_OUT) return null
            return TopRecord(words[1], version, songs, out)
        }

        fun isVideoID(id: String): Boolean =
            id.length == ID_LENGTH && id.all { isLetterOrDigit(it) || it == '-' || it == '_' }

        /** Digits of the Latin script only: Kotlin's own reading takes others too, which the Apple app does not. */
        fun number(text: String): Long? = text.takeIf { digits -> digits.all { it.code < 128 } }?.toLongOrNull()

        private fun ids(text: String): List<String>? =
            text.takeIf { it.isNotEmpty() && it.length % ID_LENGTH == 0 }
                ?.chunked(ID_LENGTH)?.takeIf { it.all(::isVideoID) }

        private fun isLetterOrDigit(c: Char): Boolean = c in 'a'..'z' || c in 'A'..'Z' || c in '0'..'9'

        /** FNV-1a: it finds damage, it does not keep anybody out. */
        private fun checksum(words: List<String>): String =
            words.joinToString(" ").encodeToByteArray()
                .fold(2_166_136_261u) { hash, byte -> (hash xor byte.toUByte().toUInt()) * 16_777_619u }
                .toString(16).padStart(8, '0')
    }
}

/**
 * The description of the account's playlist: a sentence for a person, the marker that says the playlist is ours, and
 * one record per device.
 */
internal object SharedTopText {
    const val INTRO = "BoomBoom keeps this list the same on your devices. Please leave the lines below as they are."
    private const val MARKER = "BoomBoomTop100"
    private const val FORMAT = 1

    /** The most a text may hold; the service takes 5,000 characters. */
    const val MAX_LENGTH = 4900

    /** The text holds six devices: the writer and the five newest others. */
    const val MAX_OTHERS = 5

    /**
     * Room every device leaves free, enough for the record of a new one without songs. Seeing its name there, the others
     * make room at their next look.
     */
    const val NEWCOMER = 50

    fun write(records: List<TopRecord>): String =
        (listOf(INTRO, "", "$MARKER $FORMAT") + records.sortedBy { it.device }.map { it.text }).joinToString("\n")

    /** The most characters this device's record may have beside [others]: an even share, and never more than they leave. */
    fun room(others: List<TopRecord>): Int {
        val all = MAX_LENGTH - NEWCOMER - write(emptyList()).length
        val free = all - others.sumOf { it.text.length + 1 } - 1
        return minOf(TopRecord.MAX_LENGTH, all / (others.size + 1) - 1, free)
    }

    /** Whether a playlist with this description is the one the app keeps. */
    fun isOurs(description: String?): Boolean = MARKER in words(description)

    /** True for a text a later version of the app wrote in a way this one does not know: it must stay as it is. */
    fun isNewer(description: String?): Boolean {
        val words = words(description)
        val index = words.indexOf(MARKER)
        val number = if (index < 0) null else words.getOrNull(index + 1)?.let(TopRecord::number)
        return number != null && number > FORMAT
    }

    /** The records that are whole, the newest of each device. Any white space may stand between the words. */
    fun read(description: String?): List<TopRecord> {
        val words = words(description)
        val start = words.indexOf(MARKER)
        if (start < 0) return emptyList()
        val records = mutableListOf<TopRecord>()
        var current = mutableListOf<String>()
        for (word in words.drop(start + 1)) {
            if (word == "device") current = mutableListOf()
            current += word
            if (current.size >= 2 && current[current.size - 2] == "sum") {
                TopRecord.read(current)?.let(records::add)
                current = mutableListOf()
            }
        }
        return newest(records)
    }

    /** The newest record of each device, newest first. */
    fun newest(records: List<TopRecord>): List<TopRecord> {
        val newest = mutableMapOf<String, TopRecord>()
        for (record in records) if (record.version > (newest[record.device]?.version ?: -1)) newest[record.device] = record
        return newest.values.sortedWith(compareByDescending<TopRecord> { it.version }.thenBy { it.device })
    }

    private fun words(description: String?): List<String> =
        description.orEmpty().split(whiteSpace).filter { it.isNotEmpty() }

    /** The White_Space of Unicode, as on the other platforms. Kotlin's own reading differs. */
    private val whiteSpace =
        Regex("[\u0009-\u000D\u0020\u0085\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000]+")
}

/** The shared list, from the records and nothing else, so that every device with the same records has the same list. */
internal object SharedTopMerge {
    /**
     * Plays summed over the records, without the songs any record keeps out; most plays first, then the best place in
     * any record, then the id.
     *
     * @param letIn Songs that stay although a record keeps them out: the ones the listener downloaded by themselves on
     * this device. Empty for everything that is written into the account.
     */
    fun list(records: List<TopRecord>, letIn: Set<String> = emptySet()): List<TopRecord.Entry> {
        val out = records.flatMapTo(mutableSetOf()) { it.out } - letIn
        val plays = mutableMapOf<String, Long>()
        val place = mutableMapOf<String, Int>()
        for (record in records) {
            record.songs.forEachIndexed { index, song ->
                if (song.id in out) return@forEachIndexed
                plays[song.id] = (plays[song.id] ?: 0) + song.plays
                place[song.id] = minOf(place[song.id] ?: Int.MAX_VALUE, index)
            }
        }
        return plays.map { (id, sum) -> TopRecord.Entry(id, sum) }
            .sortedWith(compareByDescending<TopRecord.Entry> { it.plays }.thenBy { place[it.id] ?: 0 }.thenBy { it.id })
            .take(TopRecord.MAX_SONGS)
    }
}
