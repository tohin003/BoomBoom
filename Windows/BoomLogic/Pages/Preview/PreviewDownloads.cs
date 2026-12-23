using BoomBoom.Core;

namespace BoomBoom.Logic.Pages;

/// <summary>
/// The preview's downloads: they arrive at once, except two that fail, one that stops half way and one that waits, so that
/// the Downloads page has something of each to show.
/// </summary>
public sealed class PreviewDownloads : IDownloadBackend
{
    private readonly HashSet<string> refused = [];
    private readonly HashSet<string> slow = [];
    private readonly HashSet<string> held = [];

    public Action<DownloadEvent>? OnDownloadEvent { get; set; }
    public Action? OnDownloadHoldChange { get; set; }
    public bool IsMeteredAllowed { get; set; }
    public bool IsWaitingForUnmetered => false;

    public void StartDownloads(IReadOnlyList<string> videoIds)
    {
        foreach (var id in videoIds)
        {
            if (held.Contains(id)) continue;
            OnDownloadEvent?.Invoke(refused.Contains(id) ? new DownloadEvent.Failed(id, "The connection dropped.")
                : slow.Contains(id) ? new DownloadEvent.Progress(id, 0.42)
                : new DownloadEvent.Finished(id, 3_200_000 + 100_000 * (id.Length % 30), "Opus 256 kbps"));
        }
    }

    public void RemoveDownloads(IReadOnlyList<string> videoIds) { }

    /// <summary>An album and a playlist kept whole, and a few songs of their own.</summary>
    public void Seed(AppServices services, PreviewCatalog catalog)
    {
        IReadOnlyList<Song> songs = [.. catalog.TracksByAlbum.Values.SelectMany(it => it).Where(it => it.IsAvailable)
            .DistinctBy(it => it.VideoId).Take(24)];
        refused.UnionWith(songs.Skip(18).Take(2).Select(it => it.VideoId));
        slow.Add(songs[20].VideoId);
        held.Add(songs[21].VideoId);
        var (id, tracks) = catalog.TracksByAlbum.First();
        var album = catalog.AlbumsById[id];
        services.Downloads.Download(tracks, new DownloadCollection(id, CollectionKind.Album, album.Title,
            string.Join(", ", album.Artists.Select(it => it.Name)), album.Artwork));
        services.Downloads.Download([.. songs.Skip(8).Take(8)],
            new DownloadCollection("PLbb_evenings", CollectionKind.Playlist, "Long evenings", Artwork: songs[8].Artwork));
        foreach (var song in songs.Skip(16)) services.Downloads.Download(song);
    }
}
