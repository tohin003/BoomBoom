namespace BoomBoom.Core;

/// <summary>A playlist's first page (title, IsEditable) and the ids of every song it holds.</summary>
public sealed record PlaylistContents(PlaylistPage Page, IReadOnlySet<string> VideoIds);

public static class PlaylistReading
{
    /// <summary>Past this many pages a playlist is taken to be endless.</summary>
    private const int MostPlaylistPages = 1000;

    /// <summary>
    /// The video ids a playlist holds, following its continuations to the end. Throws if it cannot be read in full,
    /// so callers never decide on a partial list.
    /// </summary>
    public static async Task<IReadOnlySet<string>> VideoIdsInPlaylistAsync(this IMusicApi api, string id, CancellationToken cancel = default) =>
        (await api.PlaylistContentsAsync(id, cancel)).VideoIds;

    /// <summary>
    /// Adds only the songs the playlist does not hold yet, each once, after reading it in full. Returns the ids sent.
    /// Throws, having sent nothing, when the playlist cannot be read.
    /// </summary>
    public static async Task<IReadOnlyList<string>> AddMissingAsync(this IMusicApi api, IReadOnlyList<string> videoIds, string playlistId, CancellationToken cancel = default)
    {
        var known = new HashSet<string>(await api.VideoIdsInPlaylistAsync(playlistId, cancel));
        var missing = ValueList.Of(videoIds.Where(known.Add).ToList());
        if (missing.Count > 0) await api.AddToPlaylistAsync(playlistId, missing, cancel);
        return missing;
    }

    /// <summary>The playlist's first page and every video id it holds.</summary>
    public static async Task<PlaylistContents> PlaylistContentsAsync(this IMusicApi api, string id, CancellationToken cancel = default)
    {
        var first = await api.PlaylistAsync(id, cancel);
        var ids = first.Tracks.Select(s => s.VideoId).ToHashSet();
        var token = first.Continuation;
        var seen = new HashSet<string>();
        while (token is not null)
        {
            if (!seen.Add(token) || seen.Count > MostPlaylistPages)
                throw new MusicApiException.Unreadable("playlist continuation does not end");
            var page = await api.PlaylistContinuationAsync(token, cancel);
            ids.UnionWith(page.Songs.Select(s => s.VideoId));
            token = page.Continuation;
        }
        return new PlaylistContents(first, ids);
    }
}
