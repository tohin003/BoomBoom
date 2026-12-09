package io.github.boomboom.models

/** A playlist's first page (title, `isEditable`) and the ids of every song it holds. */
data class PlaylistContents(val page: PlaylistPage, val videoIds: Set<String>)

/** Past this many pages a playlist is taken to be endless. */
private const val MOST_PLAYLIST_PAGES = 1000

/**
 * The video ids a playlist holds, following its continuations to the end. Throws if the playlist cannot be read in
 * full (an error, a repeated continuation, an endless one), so callers never decide on a partial list.
 */
suspend fun MusicAPI.videoIdsInPlaylist(id: String): Set<String> = playlistContents(id).videoIds

/**
 * Adds to a playlist only the songs it does not hold yet, each once, after reading it in full. Returns the ids it sent:
 * none when the playlist held them all. Throws, having sent nothing, when the playlist cannot be read.
 */
suspend fun MusicAPI.addMissing(videoIds: List<String>, playlistId: String): List<String> {
    val known = videoIdsInPlaylist(playlistId).toMutableSet()
    val missing = videoIds.filter { known.add(it) }
    if (missing.isNotEmpty()) addToPlaylist(playlistId, missing)
    return missing
}

/** The playlist's first page and every video id it holds, read the same way as [videoIdsInPlaylist]. */
suspend fun MusicAPI.playlistContents(id: String): PlaylistContents {
    val first = playlist(id)
    val ids = first.tracks.map { it.videoId }.toMutableSet()
    var token = first.continuation
    val seen = HashSet<String>()
    while (token != null) {
        if (!seen.add(token) || seen.size > MOST_PLAYLIST_PAGES) {
            throw MusicAPIError.Unreadable("playlist continuation does not end")
        }
        val page = playlistContinuation(token)
        page.songs.mapTo(ids) { it.videoId }
        token = page.continuation
    }
    return PlaylistContents(first, ids)
}
