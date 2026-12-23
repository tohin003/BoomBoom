package io.github.boomboom.logic

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement

/** What was played with one of the listener's accounts: the counts, the songs kept out, what is known of its list. */
internal data class ListeningPart(
    /** Also the id of the collection its songs are kept in on this phone. */
    val id: String,
    val owner: Owner = Owner(),
    /** Every song counted, most recently played first. */
    val listens: List<Listen> = emptyList(),
    val keptOut: Set<String> = emptySet(),
    val shared: SharedTop = SharedTop(SharedTop.newDevice()),
) {
    /** Whose it is. Nobody's (neither known) was counted before any sign-in: the first account that signs in gets it. */
    @Serializable
    data class Owner(
        val handle: String? = null,
        /** The browser profile the account is signed in to. Null while it is signed out. */
        val profile: String? = null,
        /** The account signed out before its handle was known. No later one can be told to be the same. */
        val isGone: Boolean = false,
    )

    /** Past [MOST_LISTENS] songs, the least played (oldest first) are forgotten. */
    fun bounded(): ListeningPart {
        if (listens.size <= MOST_LISTENS) return this
        val forgotten = listens.sortedWith(compareBy<Listen>({ it.plays }, { it.lastPlayed }))
            .take(listens.size - MOST_LISTENS).map { it.id }.toSet()
        return copy(listens = listens.filter { it.id !in forgotten })
    }

    /** With what was counted before the account turned out to be this one. */
    fun with(late: ListeningPart): ListeningPart {
        val counts = (listens + late.listens).groupBy { it.id }.values.map { same ->
            same.maxBy { it.lastPlayed }.copy(plays = same.sumOf { it.plays })
        }
        return copy(
            listens = counts.sortedWith(compareByDescending<Listen> { it.lastPlayed }.thenBy { it.id }),
            keptOut = keptOut + late.keptOut,
        ).bounded()
    }

    companion object {
        const val MOST_LISTENS = 2000
    }
}

/** The part that is shown and counted in, and the other accounts' parts. Changes hands only in [follow]. */
internal data class ListeningBook(val part: ListeningPart, val others: List<ListeningPart> = emptyList()) {
    val parts: List<ListeningPart> get() = listOf(part) + others

    /** Changes the part with this id. One that is gone by now stays gone. */
    fun change(id: String, change: ListeningPart.() -> ListeningPart) =
        ListeningBook(if (part.id == id) part.change() else part, others.map { if (it.id == id) it.change() else it })

    class Followed(val book: ListeningBook, val added: List<String>)

    /**
     * Turns to the part of the account that is active now. Without one, the last account's part stays.
     *
     * @param accounts Every signed-in account.
     * @param left The browser profiles that were signed out since the last call.
     * @return The book, and the ids of the parts that were added to another one.
     */
    fun follow(accounts: List<SessionAccount>, left: Set<String>): Followed {
        val parts = parts.map { part ->
            val owner = part.owner
            when {
                owner.profile !in left -> part
                owner.handle == null -> part.copy(owner = ListeningPart.Owner(isGone = true))
                else -> part.copy(owner = owner.copy(profile = null))
            }
        }.toMutableList()
        var current = part.id
        val added = mutableListOf<String>()
        for (account in accounts) {
            val handle = account.handle ?: continue
            parts.replaceAll { part ->
                val isAnother = part.owner.profile == account.id && part.owner.handle != null && part.owner.handle != handle
                if (isAnother) part.copy(owner = part.owner.copy(profile = null)) else part
            }
            val index = parts.indexOfFirst { it.owner == ListeningPart.Owner(profile = account.id) }
            if (index < 0) continue
            val known = parts.indexOfFirst { it.owner.handle == handle }
            if (known < 0) {
                parts[index] = parts[index].copy(owner = ListeningPart.Owner(handle, account.id))
                continue
            }
            val late = parts[index]
            parts[known] = parts[known].with(late)
            if (current == late.id) current = parts[known].id
            added += late.id
            parts.removeAt(index)
        }
        accounts.firstOrNull { it.isActive }?.let { active ->
            val handle = active.handle
            var index = parts.indexOfFirst { if (handle != null) it.owner.handle == handle else it.owner.profile == active.id }
            if (index < 0) index = parts.indexOfFirst { it.owner == ListeningPart.Owner() }
            if (index < 0) {
                parts += ListeningPart("${ListeningStore.TOP_COLLECTION_ID}.${SharedTop.newDevice()}")
                index = parts.lastIndex
            }
            val part = parts[index]
            parts[index] = part.copy(owner = ListeningPart.Owner(handle ?: part.owner.handle, active.id))
            current = parts[index].id
        }
        return Followed(ListeningBook(parts.first { it.id == current }, parts.filter { it.id != current }), added)
    }

    /** Null while it is not known, and for an account without one. */
    private val SessionAccount.handle: String? get() = account?.handle?.trim()?.takeIf { it.isNotEmpty() }
}

/** The file of the listening. */
@Serializable
internal class SavedListening(private val part: Part, private val others: List<Part> = emptyList()) {
    constructor(book: ListeningBook) : this(Part(book.part), book.others.map(::Part))

    fun book() = ListeningBook(part.part(), others.map { it.part() })

    @Serializable
    class Part(
        private val id: String,
        private val owner: ListeningPart.Owner,
        private val listens: List<Listen>,
        private val keptOut: Set<String>,
        private val shared: JsonElement? = null,
    ) {
        constructor(part: ListeningPart) : this(
            part.id, part.owner, part.listens, part.keptOut,
            BoomJson.encodeToJsonElement(SharedTop.serializer(), part.shared),
        )

        fun part() = ListeningPart(id, owner, listens, keptOut, sharedTop(shared))
    }

    /** The file of the versions before 1.2, which had one list for all accounts. */
    @Serializable
    class Old(
        private val listens: List<Listen>,
        private val keptOut: Set<String> = emptySet(),
        private val shared: JsonElement? = null,
    ) {
        /** It goes to the account it was shared with, else to the first one that is active. */
        fun part(): ListeningPart {
            val account = shared?.let { decodeOrNull(Account.serializer(), it) }?.account
            val known = sharedTop(shared)
            // Records of an account that is gone must not be written to the next one.
            val kept = if (account == null) SharedTop(known.device, known.tried) else known
            return ListeningPart(ListeningStore.TOP_COLLECTION_ID, ListeningPart.Owner(profile = account), listens, keptOut, kept)
        }

        @Serializable
        private class Account(val account: String? = null)
    }
}

/** What cannot be read here is read from the account again; it must never cost the counts. */
private fun sharedTop(saved: JsonElement?): SharedTop =
    saved?.let { decodeOrNull(SharedTop.serializer(), it) }?.takeIf { it.device.isNotEmpty() }
        ?: SharedTop(SharedTop.newDevice())
