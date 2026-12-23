package io.github.boomboom.logic

import io.github.boomboom.logic.TopRecord.Entry
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** The text of a record, reading it back, and the merge: the same on every platform (test h of the contract). */
class SharedTopTextTests {
    private val record = TopRecord(
        "k3J9xQ2a", 1_766_430_000,
        listOf(Entry("aaaaaaaaaa1", 12), Entry("-_aaaaaaaa2", 12), Entry("aaaaaaaaaa3", 7)),
        listOf("aaaaaaaaaa4"),
    )

    @Test
    fun h_aRecordIsReadBackAsItWasWritten() {
        assertTrue(
            record.text.startsWith("device k3J9xQ2a 1766430000 0=aaaaaaaaaa4 12=aaaaaaaaaa1-_aaaaaaaa2 7=aaaaaaaaaa3 sum "),
        )
        val text = SharedTopText.write(listOf(record))
        assertTrue(SharedTopText.isOurs(text))
        assertEquals(listOf(record), SharedTopText.read(text))
        assertEquals(listOf(record), SharedTopText.read(text.replace(" ", "\n\t ")))
        assertFalse(SharedTopText.isOurs("My songs") || SharedTopText.isOurs(null))
        assertTrue(SharedTopText.read("").isEmpty())
        assertFalse(record.text.any { it in "@#:/.<>" })
    }

    @Serializable
    private class Example(val name: String, val text: String, val read: List<String>)

    /** Written by the Apple app's own code (SharedTopRecord.swift of 6f96be7), damaged and odd ones among them. */
    private val examples: List<Example> =
        Json.decodeFromString(javaClass.getResource("/shared-top-records.json")!!.readText())

    @Test
    fun h_theAppleAppsTextsAreReadTheSame() {
        assertEquals(38, examples.size)
        for (example in examples) {
            assertEquals(example.read, SharedTopText.read(example.text).map { it.text }, example.name)
        }
    }

    @Test
    fun h_theSameRecordsAreWrittenTheSame() {
        fun id(n: Int) = ("-_Az"[n % 4] + "$n" + "-----------").take(11)
        fun out(count: Int) = (100 until 100 + count).map(::id)
        fun hundred(plays: (Int) -> Int) = (0 until 100).map { Entry(id(it), plays(it).toLong()) }
        val noughts = examples.first { it.name == "noughts" }.text.substringAfter("k3J9xQ2a ").substringBefore(" ").toLong()
        val written = mapOf(
            "nothing" to TopRecord("k3J9xQ2a", 1_766_430_000, emptyList(), emptyList()),
            "one" to TopRecord("k3J9xQ2a", 1_766_430_000, listOf(Entry(id(1), 1)), emptyList()),
            "forty kept out" to TopRecord("Z", 0, listOf(Entry(id(1), 2)), out(40)),
            "hundred" to TopRecord("k3J9xQ2a", 1_766_430_000, hundred { 34 - it / 3 }, emptyList()),
            "hundred equal" to TopRecord("k3J9xQ2a", 1_766_430_000, hundred { 7 }, out(10)),
            "hundred large and kept out" to
                TopRecord("abcdefghijkmnpqr", 1_000_000_000_000, hundred { 1_000_000_000 - it }, out(60)),
            "noughts" to TopRecord("k3J9xQ2a", noughts, listOf(Entry(id(1), 1)), emptyList()),
        ).mapValues { it.value.cut(TopRecord.MAX_LENGTH) }
        for ((name, record) in written) {
            assertEquals(examples.first { it.name == name }.text, SharedTopText.write(listOf(record)), name)
        }
        val three = listOf("one", "forty kept out", "hundred large and kept out").map(written::getValue)
        assertEquals(examples.first { it.name == "three devices" }.text, SharedTopText.write(three))
    }

    @Test
    fun h_noChangedCharacterPasses() {
        val text = record.text
        for (index in text.indices.filter { text[it] != ' ' }) {
            for (new in "x9= ".filter { it != text[index] }) {
                val changed = text.replaceRange(index, index + 1, new.toString())
                assertTrue(SharedTopText.read("BoomBoomTop100 1 $changed").isEmpty(), changed)
            }
        }
        for (length in text.indices) assertTrue(SharedTopText.read("BoomBoomTop100 1 " + text.take(length)).isEmpty())
    }

    @Test
    fun h_theLongestRecordFits() {
        val songs = (0 until 150).map { Entry(vid("s$it"), 90_000L - it) }
        val long = TopRecord("k3J9xQ2a", 1_766_430_000, songs, (0 until 60).map { vid("o$it") }).cut(TopRecord.MAX_LENGTH)
        assertTrue(long.text.length <= 1600 && long.out.size == 40 && long.songs.size > 50)
        assertEquals(songs.take(long.songs.size), long.songs)
    }

    @Test
    fun h_theMergeIsTheSameInAnyOrder() {
        val one = TopRecord("one", 1, listOf(Entry("x", 5), Entry("y", 3)), emptyList())
        val two = TopRecord("two", 2, listOf(Entry("z", 5), Entry("y", 2)), emptyList())
        val three = TopRecord("three", 3, listOf(Entry("w", 9)), listOf("x"))
        fun ids(records: List<TopRecord>, letIn: Set<String> = emptySet()) =
            SharedTopMerge.list(records, letIn).map { it.id }
        // Equal plays: the best place in any record, then the id.
        assertEquals(listOf("x", "z", "y"), ids(listOf(one, two)))
        assertEquals(SharedTopMerge.list(listOf(one, two)), SharedTopMerge.list(listOf(two, one)))
        assertEquals(listOf("w", "z", "y"), ids(listOf(one, two, three)))
        assertEquals(listOf("w", "x", "z", "y"), ids(listOf(one, two, three), setOf("x")))
    }

    @Test
    fun aCutTakesSongsOutsideTheListFirstAndFromTheEndThen() {
        val songs = listOf("a", "b", "c", "d").mapIndexed { index, name -> Entry(vid(name), 9L - index) }
        val whole = TopRecord("k3J9xQ2a", 1_766_430_000, songs, listOf(vid("o")))
        fun left(limit: Int) = whole.cut(limit, listOf(Entry(vid("b"), 8), Entry(vid("d"), 6)))
            .also { assertTrue(it.text.length <= limit) }.let { cut -> cut.songs.map { it.id.trimEnd('-') } + cut.out.size }
        val length = whole.text.length
        assertEquals(listOf("a", "b", "c", "d", 1), left(length))
        assertEquals(listOf("a", "b", "d", 1), left(length - 1))
        assertEquals(listOf("b", "d", 1), left(length - 15))
        assertEquals(listOf("b", 1), left(length - 29))
        assertEquals(listOf(0), left(39))
    }

    @Test
    fun h_theSameTextOnEveryPlatform() {
        val other = TopRecord("Zz9", 1_766_430_001, emptyList(), emptyList())
        val text = """
            BoomBoom keeps this list the same on your devices. Please leave the lines below as they are.

            BoomBoomTop100 1
            device Zz9 1766430001 sum 2cf933a2
            device k3J9xQ2a 1766430000 0=aaaaaaaaaa4 12=aaaaaaaaaa1-_aaaaaaaa2 7=aaaaaaaaaa3 sum 3e7ae62e
        """.trimIndent()
        assertEquals(text, SharedTopText.write(listOf(record, other)))
        assertEquals(listOf(other, record), SharedTopText.read(text))
    }

    @Test
    fun h_whatIsCutFirst() {
        val songs = (0 until 10).map { Entry(vid("s$it"), 20L - it) }
        val record = TopRecord("k3J9xQ2a", 0, songs, emptyList())
        val list = listOf(9, 0, 8, 1, 2, 3, 4).map { songs[it] }
        fun left(limit: Int) = record.cut(limit, list).songs.map { it.id.trimEnd('-') }
        val bare = "device k3J9xQ2a 1800000000 sum 12345678".length
        assertEquals((0 until 10).map { "s$it" }, left(TopRecord.MAX_LENGTH))
        assertEquals((0 until 10).filter { it != 7 }.map { "s$it" }, left(bare + 9 * 15))
        assertEquals(listOf("s0", "s8", "s9"), left(bare + 3 * 15))
        val out = record.copy(out = listOf(vid("x"), vid("y")))
        assertEquals(listOf(vid("x")), out.cut(bare + 14, list).out)
        assertTrue(record.copy(out = listOf(vid("x"))).cut(0, list).isEmpty)
    }

    @Test
    fun theOthersLeaveAnEvenShareOrWhatIsFree() {
        fun full(name: String, room: Int) =
            TopRecord(name.repeat(8), 1_766_430_000, (0 until 100).map { Entry(vid("$name$it"), 500L - it) }, emptyList())
                .cut(room)
        assertEquals(TopRecord.MAX_LENGTH, SharedTopText.room(emptyList()))
        val all = SharedTopText.MAX_LENGTH - SharedTopText.NEWCOMER - SharedTopText.write(emptyList()).length
        val small = listOf(full("a", 700), full("b", 700), full("c", 700))
        assertEquals(all / 4 - 1, SharedTopText.room(small))
        val large = listOf(full("a", 1600), full("b", 1600), full("c", 900))
        val own = full("d", SharedTopText.room(large))
        val text = SharedTopText.write(large + own)
        assertTrue(text.length in 4800..SharedTopText.MAX_LENGTH - SharedTopText.NEWCOMER, "${text.length}")
    }
}
