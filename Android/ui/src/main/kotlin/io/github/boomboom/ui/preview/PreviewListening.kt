package io.github.boomboom.ui.preview

import io.github.boomboom.logic.AppServices

/**
 * Gives a preview's [AppServices] something listened to, so the "Recently played" and "Most listened" shelves and
 * "My Top 100" have something to show. For screen tests and previews; the real app counts real plays. The same
 * recipe as the iPhone app's preview data.
 */
object PreviewListening {
    /** A fixed moment the plays are counted from, so that their order is the same on every run. */
    private const val START = 1_800_000_000_000L

    /**
     * Songs from five albums: about four dozen heard once, the first fourteen of them played again 14, 13, ... 1 times (so 15, 14, ... 2 plays in all).
     * Switches on keeping the top songs on the phone when [keepsTop] is true (off, as on a new install, otherwise).
     */
    fun seed(services: AppServices, catalog: PreviewCatalog, keepsTop: Boolean = false) {
        services.listening.keepsTopDownloaded = keepsTop
        val songs = ALBUM_IDS.flatMap { catalog.tracksByAlbum.getValue(it) }
        check(songs.size > 20) { "The preview albums changed: too few songs to rank." }
        services.listening.seed(songs, START - 3_600_000L)
        var tick = 0L
        for (round in 1..14) {
            for ((index, song) in songs.take(14).withIndex()) {
                if (14 - index < round) continue
                tick += 1
                services.listening.record(song, START + tick * 1000L)
            }
        }
    }

    private val ALBUM_IDS = listOf(
        "MPREb_afterhoursatlas", "MPREb_kodachromeweather", "MPREb_smallhours", "MPREb_tinroofpsalms",
        "MPREb_fieldnotesforlovers",
    )
}
