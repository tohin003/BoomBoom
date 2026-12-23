namespace BoomBoom.Logic;

/// <summary>The audio kept on this computer so songs start at once and replay without the network.</summary>
public interface IAudioCacheBackend
{
    Task<long> UsedBytesAsync(CancellationToken cancel = default);
    Task<int> SongCountAsync(CancellationToken cancel = default);
    Task ClearAsync(CancellationToken cancel = default);
    long LimitBytes { get; set; }
}

/// <param name="LimitBytes">The most the cache may hold; the least recently played songs go first.</param>
public sealed record CacheState(long UsedBytes = 0, int SongCount = 0, long LimitBytes = CacheState.DefaultLimitBytes)
{
    public const long DefaultLimitBytes = 2_000_000_000;
}

public sealed class CacheStore
{
    private const string LimitKey = "cache.limitBytes";

    public static readonly IReadOnlyList<long> LimitChoices =
        [500_000_000, 1_000_000_000, 2_000_000_000, 5_000_000_000, 10_000_000_000];

    private readonly IAudioCacheBackend? backend;
    private readonly IKeyValueStore storage;

    public CacheStore(IAudioCacheBackend? backend, IKeyValueStore storage)
    {
        this.backend = backend;
        this.storage = storage;
        State = new(new CacheState(LimitBytes: storage.GetLong(LimitKey) ?? CacheState.DefaultLimitBytes));
        if (backend is not null) backend.LimitBytes = LimitBytes;
    }

    public Observable<CacheState> State { get; }

    public long UsedBytes => State.Value.UsedBytes;
    public int SongCount => State.Value.SongCount;

    public long LimitBytes
    {
        get => State.Value.LimitBytes;
        set
        {
            State.Value = State.Value with { LimitBytes = value };
            if (backend is not null) backend.LimitBytes = value;
            storage.Set(LimitKey, value);
        }
    }

    public async Task RefreshAsync(CancellationToken cancel = default)
    {
        if (backend is null) return;
        var used = await backend.UsedBytesAsync(cancel);
        var count = await backend.SongCountAsync(cancel);
        State.Value = State.Value with { UsedBytes = used, SongCount = count };
    }

    public async Task ClearAsync(CancellationToken cancel = default)
    {
        if (backend is not null) await backend.ClearAsync(cancel);
        await RefreshAsync(cancel);
    }
}
