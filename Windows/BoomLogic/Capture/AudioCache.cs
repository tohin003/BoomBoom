namespace BoomBoom.Logic;

/// <summary>
/// Songs kept on the computer after they were fetched once: they start at once and play without the network. When the folder
/// passes its limit, the songs played longest ago go first. Writes, trimming and totals run away from the UI thread.
/// </summary>
public sealed class AudioCache : IAudioCacheBackend
{
    private readonly TrackFolder folder;
    private readonly INativeEngine engine;
    private readonly TimeProvider time;
    private long limit = CacheState.DefaultLimitBytes;

    public AudioCache(string folder, INativeEngine engine, TimeProvider? time = null)
    {
        this.folder = new TrackFolder(folder);
        this.engine = engine;
        this.time = time ?? TimeProvider.System;
    }

    public long LimitBytes
    {
        get => Interlocked.Read(ref limit);
        set
        {
            Interlocked.Exchange(ref limit, value);
            folder.Run(Trim);
        }
    }

    public bool Contains(string videoId) => File.Exists(folder.AudioFile(videoId));

    /// <summary>Reads a kept song. A few megabytes from the disk: quick enough to do on a click.</summary>
    public KeptTrack? Load(string videoId)
    {
        var file = folder.AudioFile(videoId);
        if (!File.Exists(file)) return null;
        if (engine.LoadTrack(file) is not { } track)
        {
            // A cut-off or outdated file is of no use.
            folder.Delete(videoId);
            return null;
        }
        Touch(file);
        return new KeptTrack(track, folder.Details(videoId));
    }

    /// <summary>Keeps a fully fetched song. A full disk only means that it is fetched again another time.</summary>
    public Task StoreAsync(CapturedTrack captured, CachedTrackDetails details)
    {
        captured.Retain();
        return folder.Run(() =>
        {
            try
            {
                if (folder.Write(captured, details) is not null) Touch(folder.AudioFile(captured.VideoId));
            }
            finally
            {
                captured.Release();
            }
            return Trim();
        });
    }

    /// <summary>"Played now": the trimming goes by this date.</summary>
    private void Touch(string file) => TrackFolder.Try(() => File.SetLastWriteTimeUtc(file, time.GetUtcNow().UtcDateTime));

    private FileInfo[] Entries()
    {
        try
        {
            return new DirectoryInfo(folder.Path).GetFiles("*" + TrackFolder.AudioEnding);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return [];
        }
    }

    private bool Trim()
    {
        var most = LimitBytes;
        var all = Entries().Select(file => (file.Name, Size: TrackFolder.Size(file.FullName), file.LastWriteTimeUtc)).ToList();
        var total = all.Sum(file => file.Size);
        foreach (var oldest in all.OrderBy(file => file.LastWriteTimeUtc))
        {
            if (total <= most) break;
            total -= oldest.Size;
            folder.Delete(Path.GetFileNameWithoutExtension(oldest.Name));
        }
        return true;
    }

    public Task<long> UsedBytesAsync(CancellationToken cancel = default) =>
        folder.Run(() => Entries().Sum(file => TrackFolder.Size(file.FullName)));

    public Task<int> SongCountAsync(CancellationToken cancel = default) => folder.Run(() => Entries().Length);

    public Task ClearAsync(CancellationToken cancel = default) => folder.Run(() =>
    {
        foreach (var file in Entries()) folder.Delete(Path.GetFileNameWithoutExtension(file.Name));
        return true;
    });
}
