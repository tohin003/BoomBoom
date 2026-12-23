using BoomBoom.Core;

namespace BoomBoom.Logic;

/// <summary>
/// The running app's machinery, put together once at start-up: the capture broker on the hidden tab, the audio engine, and
/// the stores the screens use. It belongs to the process, not to a window. Made and used on the UI thread.
/// <para>The counts, My Top 100, the playlist index and the update check join here with the slice that brings their stores:
/// made in the constructor beside <see cref="Session"/>, set going in <see cref="Start"/>.</para>
/// </summary>
public sealed class BoomRuntime : IDisposable
{
    private readonly StreamBroker broker;
    private readonly Action<string>? trace;
    private readonly TimeProvider time;

    /// <summary>The song the listener waits for, and since when: for the trace.</summary>
    private (Guid Entry, long Since)? awaited;

    /// <param name="dataFolder">Holds the cached songs, the downloads and their list.</param>
    /// <param name="trace">Takes a line for the log. It is called on any thread.</param>
    public BoomRuntime(IMusicApi api, ICaptureTab tab, ISessionBackend session, INativeEngine engine, INetworkWatch network,
        IKeyValueStore storage, string dataFolder, Action<string>? trace = null, TimeProvider? time = null)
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
        Engine.OnOutputChange = output => Equalizer.OutputChanged(output.HasDevice ? output.DeviceName : null);
        Downloads = new DownloadStore(Engine, storage, library.IndexFile, time);
        Session = new SessionStore(api, session, storage);
        Cache = new CacheStore(cache, storage);
    }

    public PlayerStore Player { get; }
    public EqualizerStore Equalizer { get; }
    public SessionStore Session { get; }
    public DownloadStore Downloads { get; }
    public CacheStore Cache { get; }
    public LiveEngine Engine { get; }

    /// <summary>After the tab was told to start.</summary>
    public void Start() => Player.State.Changed += TraceFirstSound;

    /// <summary>Ends the music and everything that runs for it. The lists are written; the settings are the caller's.</summary>
    public void Dispose()
    {
        Player.State.Changed -= TraceFirstSound;
        Downloads.SaveNow();
        Engine.Dispose();
        broker.Dispose();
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
