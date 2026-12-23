using BoomBoom.Core;

namespace BoomBoom.Logic.Pages;

/// <summary>Where the downloads of songs, albums and playlists stand, for rows and cards. One lookup for each list of downloads.</summary>
public sealed class DownloadMarks(DownloadStore store)
{
    private DownloadsState? known;
    private Dictionary<string, DownloadItem> songs = [];
    private Dictionary<string, DownloadCollection> collections = [];

    /// <summary>Null when it was never asked for (an album or playlist: not as a whole).</summary>
    public DownloadItem.Status? Of(MusicItem item)
    {
        if (!ReferenceEquals(known, store.State.Value))
        {
            known = store.State.Value;
            songs = known.Items.DistinctBy(it => it.Id).ToDictionary(it => it.Id);
            collections = known.Collections.DistinctBy(it => it.Id).ToDictionary(it => it.Id);
        }
        return item switch
        {
            MusicItem.OfSong it => songs.GetValueOrDefault(it.Song.VideoId)?.State,
            MusicItem.OfAlbum it => OfCollection(it.Album.Id),
            MusicItem.OfPlaylist it => OfCollection(it.Playlist.Id),
            _ => null,
        };
    }

    /// <summary>Arriving while any song is still to come, failed when some could not be fetched, downloaded when all are in.</summary>
    private DownloadItem.Status? OfCollection(string id)
    {
        if (collections.GetValueOrDefault(DownloadCollector.Key(id)) is not { } collection) return null;
        List<DownloadItem> items = [.. collection.SongIds.Select(it => songs.GetValueOrDefault(it)).OfType<DownloadItem>()];
        if (items.Count == 0) return null;
        var done = items.Count(it => it.IsDownloaded);
        var failed = items.Count(it => it.State is DownloadItem.Status.Failed);
        if (done == items.Count) return new DownloadItem.Status.Downloaded();
        return done + failed == items.Count
            ? new DownloadItem.Status.Failed($"{failed} couldn't be downloaded")
            : new DownloadItem.Status.Downloading((double)done / items.Count);
    }

    public static string Words(DownloadItem.Status state) => state switch
    {
        DownloadItem.Status.Waiting => "Waiting to download",
        DownloadItem.Status.Downloading it => $"Downloading, {Math.Round(it.Fraction * 100)} per cent",
        DownloadItem.Status.Downloaded => "Downloaded",
        _ => "Couldn't download",
    };
}

/// <summary>
/// Loads every song of an album or a playlist (a long playlist comes in parts) and then downloads them as one collection.
/// One for the window, so a page shows "collecting" even when a menu elsewhere started it, and it carries on when the page
/// is closed.
/// </summary>
/// <param name="notify">Says that the list was cut, or could not be loaded.</param>
public sealed class DownloadCollector(IMusicApi api, DownloadStore store, Action<string> notify)
{
    /// <summary>The most songs one album or playlist downloads: beyond it, a playlist would fill the disk by surprise.</summary>
    public const int SongLimit = 1000;

    /// <summary>What a page already holds, so it is not asked for again.</summary>
    public sealed record Seed(DownloadCollection Entry, IReadOnlyList<Song> Songs, string? Continuation);

    private readonly Dictionary<string, CancellationTokenSource> runs = [];

    /// <summary>Collections whose songs are being gathered, with how many have been found so far.</summary>
    public Observable<IReadOnlyDictionary<string, int>> Collecting { get; } = new(new Dictionary<string, int>());

    /// <summary>The one form of an id that downloads are kept under: a page's link carries "VLPL…" where shelves carry "PL…".</summary>
    public static string Key(string id) => id.StartsWith("VL", StringComparison.Ordinal) ? id[2..]
        : id.StartsWith("MPSP", StringComparison.Ordinal) ? id[4..] : id;

    public bool IsCollecting(string id) => runs.ContainsKey(Key(id));

    public static DownloadCollection EntryOf(AlbumPage page) => new(Key(page.Album.Id), CollectionKind.Album, page.Album.Title,
        string.Join(", ", page.Album.Artists.Select(it => it.Name)), page.Album.Artwork);

    public static DownloadCollection EntryOf(PlaylistPage page) => new(Key(page.Playlist.Id), CollectionKind.Playlist,
        page.Playlist.Title, page.AuthorName ?? page.Playlist.DetailText, page.Playlist.Artwork);

    public async void Download(CollectionKind kind, string id, Seed? seed = null)
    {
        var key = Key(id);
        if (runs.ContainsKey(key)) return;
        var run = runs[key] = new CancellationTokenSource();
        Count(key, seed?.Songs.Count ?? 0);
        try
        {
            seed ??= kind == CollectionKind.Album ? SeedOf(await api.AlbumAsync(key, run.Token)) : SeedOf(await api.PlaylistAsync(key, run.Token));
            List<Song> songs = [.. seed.Songs];
            var token = seed.Continuation;
            while (token is not null && songs.Count < SongLimit)
            {
                run.Token.ThrowIfCancellationRequested();
                Count(key, songs.Count);
                var part = await api.PlaylistContinuationAsync(token, run.Token);
                songs.AddRange(part.Songs);
                token = part.Songs.Count == 0 ? null : part.Continuation;
            }
            run.Token.ThrowIfCancellationRequested();
            Finish(key);
            // A playlist may hold a song twice; the download keeps it once, in its first place.
            List<Song> unique = [.. songs.DistinctBy(it => it.VideoId)];
            if (!unique.Any(it => it.IsAvailable))
            {
                notify($"None of the songs of “{seed.Entry.Title}” can be played, so there is nothing to download.");
                return;
            }
            store.Download([.. unique.Take(SongLimit)], seed.Entry with { Id = key });
            if (unique.Count > SongLimit || token is not null)
                notify($"“{seed.Entry.Title}” is longer than {SongLimit} songs. Its first {SongLimit} are being downloaded.");
        }
        catch (Exception error)
        {
            if (run.IsCancellationRequested) return;
            Finish(key);
            notify($"Couldn't download this {(kind == CollectionKind.Album ? "album" : "playlist")}. " + Loading.UserMessage(error));
        }
    }

    /// <summary>Stops gathering a collection's songs; nothing is downloaded.</summary>
    public void Cancel(string id)
    {
        if (runs.GetValueOrDefault(Key(id)) is not { } run) return;
        run.Cancel();
        Finish(Key(id));
    }

    private static Seed SeedOf(AlbumPage page) => new(EntryOf(page), page.Tracks, null);
    private static Seed SeedOf(PlaylistPage page) => new(EntryOf(page), page.Tracks, page.Continuation);

    private void Count(string key, int found) => Collecting.Value = new Dictionary<string, int>(Collecting.Value) { [key] = found };

    private void Finish(string key)
    {
        runs.Remove(key);
        Collecting.Value = Collecting.Value.Where(it => it.Key != key).ToDictionary();
    }
}
