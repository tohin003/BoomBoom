using BoomBoom.Core;

namespace BoomBoom.Logic;

/// <summary>
/// The running app's machinery, put together once at start-up: the capture broker on the hidden tab, the audio engine, and
/// the stores the screens use. It belongs to the process, not to a window. Made and used on the UI thread.
/// </summary>
public sealed class BoomRuntime : IDisposable
{
    private readonly StreamBroker broker;
    private readonly Action<string>? trace;
    private readonly TimeProvider time;

    /// <summary>The account change last acted on.</summary>
    private (int Revision, bool IsSignedIn) account;

    /// <summary>The song the listener waits for, and since when: for the trace.</summary>
    private (Guid Entry, long Since)? awaited;

    /// <param name="dataFolder">Holds the cached songs, the downloads and their list.</param>
    /// <param name="trace">Takes a line for the log. It is called on any thread.</param>
    /// <param name="build">The app's own build number. Without one, no newer version is looked for.</param>
    /// <param name="updateHandler">Carries the look for a newer version; the network when null.</param>
    /// <param name="updateAddress">Where the look goes; the website when null.</param>
    public BoomRuntime(IMusicApi api, ICaptureTab tab, ISessionBackend session, INativeEngine engine, INetworkWatch network,
        IKeyValueStore storage, string dataFolder, Action<string>? trace = null, TimeProvider? time = null,
        long? build = null, HttpMessageHandler? updateHandler = null, Uri? updateAddress = null)
    {
        this.trace = trace;
        this.time = time ?? TimeProvider.System;
        var cache = new AudioCache(Path.Combine(dataFolder, "Cache"), engine, time);
        var library = new DownloadLibrary(Path.Combine(dataFolder, "Downloads"), engine);
        broker = new StreamBroker(tab, engine, cache, library, network, storage, trace, time);
        Engine = new LiveEngine(broker, engine, network, trace, time);
        Player = new PlayerStore(api, Engine, storage, time);
        Equalizer = new EqualizerStore(storage, engine, time);
        Equalizer.Attach(Engine);
        Engine.IsLoudnessNormalizationEnabled = Equalizer.Settings.IsLoudnessNormalizationEnabled;
        Equalizer.State.Changed += state => Engine.IsLoudnessNormalizationEnabled = state.Settings.IsLoudnessNormalizationEnabled;
        Engine.OnOutputChange = output =>
            Equalizer.OutputChanged(output.HasDevice ? output.DeviceName : null, output.IsOwnSpeaker);
        Downloads = new DownloadStore(Engine, storage, library.IndexFile, time);
        Session = new SessionStore(api, session, storage);
        Cache = new CacheStore(cache, storage);
        // Kept with the app's own files: a store that forgot the counts would have to guess them from the kept songs.
        Listening = new ListeningStore(Downloads, storage, Path.Combine(dataFolder, "Listening.json"), this.time);
        Player.OnListen = song => Listening.Record(song);
        Playlists = new PlaylistIndex(api, Path.Combine(dataFolder, "Playlists.json"));
        TopSharing = new TopSharing(api, Session, Listening, this.time);
        if (build is { } own) Updates = new UpdateStore(own, storage, updateHandler, updateAddress, this.time);
    }

    public PlayerStore Player { get; }
    public EqualizerStore Equalizer { get; }
    public SessionStore Session { get; }
    public DownloadStore Downloads { get; }
    public CacheStore Cache { get; }
    public LiveEngine Engine { get; }
    public ListeningStore Listening { get; }
    public PlaylistIndex Playlists { get; }
    public TopSharing TopSharing { get; }
    public UpdateStore? Updates { get; }

    /// <summary>After the tab was told to start.</summary>
    public void Start()
    {
        Player.State.Changed += TraceFirstSound;
        Session.State.Changed += FollowAccounts;
        FollowAccounts(Session.State.Value);
        TopSharing.Start();
        Updates?.Start();
    }

    /// <summary>Ends the music and everything that runs for it. The lists are written; the settings are the caller's.</summary>
    public void Dispose()
    {
        Player.State.Changed -= TraceFirstSound;
        Session.State.Changed -= FollowAccounts;
        TopSharing.Dispose();
        Updates?.Dispose();
        Downloads.SaveNow();
        Engine.Dispose();
        broker.Dispose();
    }

    /// <summary>The window was shown: the other devices may have played something meanwhile.</summary>
    public void LookSoon() => TopSharing.LookSoon();

    /// <summary>The playlists' record is forgotten and read again when the account changes.</summary>
    private void FollowAccounts(SessionState state)
    {
        if (account == (state.Revision, state.IsSignedIn)) return;
        var isAnother = account.Revision != state.Revision;
        account = (state.Revision, state.IsSignedIn);
        if (isAnother) Playlists.Clear();
        // Not awaited, so a switch during a read clears at once; the index drops the older read's answer.
        if (state.IsSignedIn) _ = Playlists.RefreshAsync();
    }

    /// <summary>One line a song: how long the listener waited from choosing it to its first sound.</summary>
    private void TraceFirstSound(PlayerState state)
    {
        switch (state.Status)
        {
            case PlaybackStatus.Loading when state.CurrentEntryId is { } entry && entry != awaited?.Entry:
                awaited = (entry, time.Now());
                break;
            case PlaybackStatus.Loading or PlaybackStatus.Buffering:
                break;
            case PlaybackStatus.Playing when awaited is { } waited && waited.Entry == state.CurrentEntryId:
                trace?.Invoke($"first sound of {state.Current?.VideoId} after {time.Now() - waited.Since} ms");
                awaited = null;
                break;
            default:
                awaited = null;
                break;
        }
    }
}
