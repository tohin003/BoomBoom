namespace BoomBoom.Logic;

/// <summary>
/// The songs the listener chose to keep. Unlike the automatic cache, nothing here is ever removed except by the listener.
/// A file that cannot be read is put aside as <c>&lt;name&gt;.damaged</c>, so that the song can be fetched again.
/// </summary>
public sealed class DownloadLibrary(string path, INativeEngine engine)
{
    private readonly TrackFolder folder = new(path);

    /// <summary>Songs told to go: they count as gone at once, although their files follow a moment later.</summary>
    private readonly HashSet<string> leaving = [];

    /// <summary>Where the list of downloads (titles, covers, what belongs to which playlist) is kept.</summary>
    public string IndexFile => Path.Combine(folder.Path, "index.json");

    public bool Contains(string videoId) => !leaving.Contains(videoId) && File.Exists(folder.AudioFile(videoId));

    /// <summary>The file's size in bytes, 0 when the song is not kept.</summary>
    public long Size(string videoId) => TrackFolder.Size(folder.AudioFile(videoId));

    public CachedTrackDetails? Details(string videoId) => folder.Details(videoId);

    /// <summary>Reads a kept song. <paramref name="wasDamaged"/>: it was kept, and is no longer.</summary>
    public KeptTrack? Load(string videoId, out bool wasDamaged)
    {
        wasDamaged = false;
        if (!Contains(videoId)) return null;
        var file = folder.AudioFile(videoId);
        var track = engine.LoadTrack(file);
        if (track is { IsComplete: true }) return new KeptTrack(track, Details(videoId));
        track?.Dispose();
        // A file that another program only holds shut cannot be moved either, and stays.
        wasDamaged = SafeFile.PutAside(file);
        return null;
    }

    /// <summary>Keeps a fully fetched song and answers how many bytes it took, null when it could not be written.</summary>
    public Task<long?> StoreAsync(CapturedTrack captured, CachedTrackDetails details)
    {
        captured.Retain();
        leaving.Remove(captured.VideoId);
        return folder.Run(() =>
        {
            try
            {
                if (!captured.Track.IsComplete) return null;
                var bytes = folder.Write(captured, details);
                if (bytes is not null) DeleteDamaged(captured.VideoId);
                return bytes;
            }
            finally
            {
                captured.Release();
            }
        });
    }

    public Task RemoveAsync(IReadOnlyList<string> videoIds)
    {
        leaving.UnionWith(videoIds);
        return folder.Run(() =>
        {
            foreach (var videoId in videoIds)
            {
                folder.Delete(videoId);
                DeleteDamaged(videoId);
            }
            return true;
        });
    }

    private void DeleteDamaged(string videoId) => TrackFolder.Try(() => File.Delete(folder.AudioFile(videoId) + ".damaged"));
}
