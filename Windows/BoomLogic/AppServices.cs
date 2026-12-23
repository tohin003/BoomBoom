using System.Net;
using BoomBoom.Core;

namespace BoomBoom.Logic;

/// <summary>Everything a screen may need, handed down to the screens.</summary>
public sealed class AppServices
{
    public AppServices(IMusicApi api, PlayerStore player, EqualizerStore equalizer, SessionStore session, CacheStore cache,
        DownloadStore downloads, ListeningStore? listening = null, PlaylistIndex? playlists = null, UpdateStore? updates = null,
        TopSharing? topSharing = null)
    {
        Api = api;
        Player = player;
        Equalizer = equalizer;
        Session = session;
        Cache = cache;
        Downloads = downloads;
        Listening = listening ?? new ListeningStore(downloads, new InMemoryKeyValueStore());
        Playlists = playlists ?? new PlaylistIndex(api);
        Updates = updates;
        TopSharing = topSharing;
        player.OnListen = song => Listening.Record(song);
    }

    public IMusicApi Api { get; }
    /// <summary>The settings on this computer, for what only a screen keeps (the earlier searches).</summary>
    public IKeyValueStore Storage { get; init; } = new InMemoryKeyValueStore();
    public PlayerStore Player { get; }
    public EqualizerStore Equalizer { get; }
    public SessionStore Session { get; }
    public CacheStore Cache { get; }
    /// <summary>The songs, albums and playlists the listener keeps on this computer.</summary>
    public DownloadStore Downloads { get; }
    /// <summary>What the listener plays most, and their top songs kept on this computer.</summary>
    public ListeningStore Listening { get; }
    /// <summary>Which of the listener's own playlists hold which songs.</summary>
    public PlaylistIndex Playlists { get; }
    /// <summary>Newer versions of the app.</summary>
    public UpdateStore? Updates { get; }
    /// <summary>Keeps My Top 100 the same on the listener's devices. Null in previews.</summary>
    public TopSharing? TopSharing { get; }

    /// <summary>
    /// A silent, self-contained set for previews and UI work: the given data source (canned data), a player that keeps
    /// time without sound, the managed response curve, and settings kept in memory apart from the real app's. Downloads
    /// "finish" at once, in memory, and no update is ever found.
    /// </summary>
    public static AppServices Preview(IMusicApi api, Account? account = null, IReadOnlyList<Account>? otherAccounts = null,
        TimeProvider? time = null, IDownloadBackend? downloadBackend = null)
    {
        var storage = new InMemoryKeyValueStore();
        var downloads = new DownloadStore(downloadBackend, storage, time: time);
        return new AppServices(api,
            new PlayerStore(api, new SimulatedEngine(time), storage, time),
            new EqualizerStore(storage, new ManagedSoundMath(), time),
            SessionStore.Preview(api, account, otherAccounts),
            new CacheStore(null, storage),
            downloads,
            new ListeningStore(downloads, storage, time: time),
            new PlaylistIndex(api),
            new UpdateStore(0, storage, new NoNetwork(), time: time))
        { Storage = storage };
    }

    private sealed class NoNetwork : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancel) =>
            Task.FromResult(new HttpResponseMessage(HttpStatusCode.NotFound));
    }
}
