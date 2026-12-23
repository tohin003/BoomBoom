using System.Globalization;
using BoomBoom.Core;

namespace BoomBoom.Logic;

/// <summary>
/// The real player: fetches each song's audio through the hidden tab (<see cref="StreamBroker"/>) and plays it through the
/// native audio engine (<see cref="INativeEngine"/>). It is also the equaliser's sound processor and the downloads' backend.
/// <para>Everything here runs on the UI thread. The engine's events are read on a thread of their own and handed here.</para>
/// </summary>
public sealed class LiveEngine : IPlaybackEngine, ISoundProcessing, IDownloadBackend, IDisposable
{
    private sealed class Loaded(Song song, CapturedTrack captured, long item, float gain)
    {
        public Song Song => song;
        public CapturedTrack Captured => captured;
        public long Item => item;
        public float Gain { get; set; } = gain;
    }

    /// <summary>
    /// Whether there is audio at the listener's place in the current song. Together with <see cref="WantsPlay"/> (what the
    /// listener asked for) this decides the state the screens see; <see cref="Report"/> is the one place that works it out.
    /// </summary>
    private abstract record Audio
    {
        /// <summary>No song is loaded.</summary>
        public sealed record None : Audio;

        /// <summary>Not in hand yet. A song that has not started is loading, one that was heard before is buffering.</summary>
        public sealed record Awaited(bool HeardBefore) : Audio;

        /// <summary>In hand: playing, or ready to.</summary>
        public sealed record Ready : Audio;

        /// <summary>The song cannot be played. The text is for the listener.</summary>
        public sealed record Failed(string Message) : Audio;
    }

    /// <summary>A paused player lets the audio device go after this long.</summary>
    private static readonly TimeSpan OutputRest = TimeSpan.FromSeconds(60);

    /// <summary>The events' thread sleeps in the engine until something happens. It looks up this often to see whether it
    /// is still wanted.</summary>
    private const int PollMilliseconds = 60_000;

    /// <summary>How far to each side a laptop's own loudspeakers stand, seen from the listener, when it is not known.</summary>
    private const float UnknownLaptopDegrees = 14;
    private float separation;

    private readonly StreamBroker broker;
    private readonly INativeEngine native;
    private readonly INetworkWatch network;
    private readonly Action<string>? trace;
    private readonly TimeProvider time;
    private readonly SynchronizationContext home;

    private Audio audio = new Audio.None();
    private EngineState? reported;
    private CancellationTokenSource? playheadReports;
    private CancellationTokenSource? outputRest;
    private bool isOutputRunning;
    private OutputInfo? heardThrough;
    private long nextItem = 1;
    private double volume = 1;
    private volatile bool isDisposed;

    /// <summary>Made on the UI thread, where everything it tells arrives.</summary>
    public LiveEngine(StreamBroker broker, INativeEngine native, INetworkWatch network, Action<string>? trace = null, TimeProvider? time = null)
    {
        this.broker = broker;
        this.native = native;
        this.network = network;
        this.trace = trace;
        this.time = time ?? TimeProvider.System;
        home = SynchronizationContext.Current ?? throw new InvalidOperationException("The engine is made on the UI thread.");
        network.Changed += UpdateDownloadHold;
        broker.OnDownload = happened => OnDownloadEvent?.Invoke(happened);
        UpdateDownloadHold();
        new Thread(ReadEvents) { IsBackground = true, Name = "boom-engine-events" }.Start();
    }

    private Loaded? Current
    {
        get;
        set
        {
            if (field != value) field?.Captured.Release();
            field = value;
        }
    }

    private Loaded? Next
    {
        get;
        set
        {
            if (field != value) field?.Captured.Release();
            field = value;
        }
    }

    private bool WantsPlay
    {
        get;
        set
        {
            field = value;
            if (value) return;
            playheadReports?.Cancel();
            RestOutputSoon();
        }
    }

    public IPlaybackEngineDelegate? Delegate { get; set; }

    /// <summary>The device the sound goes to is another one now. The name is never for a log.</summary>
    public Action<OutputInfo>? OnOutputChange { get; set; }

    public void Dispose()
    {
        if (isDisposed) return;
        Stop();
        isDisposed = true;
        outputRest?.Cancel();
        native.StopOutput();
        isOutputRunning = false;
        network.Changed -= UpdateDownloadHold;
        broker.OnDownload = null;
    }

    private void ReadEvents()
    {
        try
        {
            while (!isDisposed)
            {
                var events = native.PollEvents(PollMilliseconds);
                if (events.Count > 0 && !isDisposed) home.Post(_ => Handle(events), null);
            }
        }
        catch (Exception e)
        {
            // An exception on this thread would end the app.
            trace?.Invoke($"the engine's events stopped: {e.GetType().Name}");
        }
    }

    // IPlaybackEngine

    public void Load(Song song, bool autoplay, double startAt)
    {
        var captured = broker.Track(song.VideoId, StreamBroker.Purpose.Playing);
        captured.Retain();
        var loaded = new Loaded(song, captured, nextItem++, GainOf(captured));
        trace?.Invoke(string.Create(CultureInfo.InvariantCulture,
            $"engine load {song.VideoId} at {startAt:F1} autoplay={autoplay} cached={captured.IsFromCache} held={captured.Track.HeldPackets}"));
        Current = loaded;
        Next = null;
        WantsPlay = autoplay;
        reported = null;
        Watch(captured);
        broker.SetPlayhead(startAt, song.VideoId);
        if (captured.Failure is { } failure)
        {
            Fail(failure);
            return;
        }
        audio = new Audio.Awaited(HeardBefore: false);
        Report();
        if (autoplay) StartOutput();
        native.Load(captured.Track, loaded.Item, startAt, autoplay, loaded.Gain);
        if (autoplay) StartPlayheadReports();
    }

    public void PrepareNext(Song? song)
    {
        if (song is null)
        {
            DropNext();
            broker.ClearUpcoming();
            return;
        }
        if (Next?.Song.VideoId == song.VideoId) return;
        var captured = broker.Track(song.VideoId, StreamBroker.Purpose.Upcoming);
        // A song that cannot be fetched is not joined on; the queue deals with it when its turn comes.
        if (captured.Failure is not null)
        {
            DropNext();
            return;
        }
        captured.Retain();
        var loaded = new Loaded(song, captured, nextItem++, GainOf(captured));
        Next = loaded;
        Watch(captured);
        native.SetNext(captured.Track, loaded.Item, loaded.Gain);
    }

    private void DropNext()
    {
        Next = null;
        native.SetNext(null, 0, 1);
    }

    public void FetchAhead(IReadOnlyList<Song> songs)
    {
        IReadOnlyList<string> wanted = network.IsMetered ? [] : [.. songs.Select(song => song.VideoId)];
        broker.KeepLater(wanted);
        foreach (var videoId in wanted)
        {
            if (videoId != Current?.Song.VideoId && videoId != Next?.Song.VideoId) broker.Track(videoId, StreamBroker.Purpose.Later);
        }
    }

    public void Play()
    {
        if (Current is null || audio is Audio.Failed) return;
        WantsPlay = true;
        StartOutput();
        native.Play();
        StartPlayheadReports();
        Report();
    }

    public void Pause()
    {
        if (Current is null) return;
        WantsPlay = false;
        native.Pause();
        Report();
    }

    public void Seek(double seconds)
    {
        if (Current is not { } current || audio is Audio.Failed) return;
        broker.SetPlayhead(seconds, current.Song.VideoId);
        native.Seek(seconds);
    }

    public void Stop()
    {
        WantsPlay = false;
        native.Stop();
        Current = null;
        Next = null;
        audio = new Audio.None();
        reported = null;
    }

    public double Position
    {
        get
        {
            if (Current is null) return 0;
            return Duration is > 0 and var length ? Math.Min(native.Position, length) : native.Position;
        }
    }

    public double Duration => Current is { } current ? current.Captured.Track.Info?.Duration ?? current.Song.Duration ?? 0 : 0;

    public double BufferedFraction => Current?.Captured.Track.CoveredFraction ?? 0;

    public string? FormatDescription
    {
        get
        {
            if (Current?.Captured is not { Track.Info: { } info } captured) return null;
            var parts = new List<string> { info.Codec == AudioCodec.Opus ? "Opus" : "AAC" };
            // What was really captured, measured from the bytes in hand, not what was advertised.
            var held = captured.Track.HeldPackets;
            if (info.PacketDuration > 0 && held > 50 && info.Timescale > 0)
            {
                var seconds = (double)held * info.PacketDuration / info.Timescale;
                parts.Add(string.Create(CultureInfo.InvariantCulture, $"{captured.Track.HeldBytes * 8 / seconds / 1000:F0} kbps"));
            }
            else if (captured.Format is { Bitrate: > 0 } offer)
            {
                parts.Add($"{offer.Bitrate / 1000} kbps");
            }
            parts.Add(Kilohertz(info.SampleRate));
            return string.Join(" · ", parts);
        }
    }

    /// <summary>The device the sound goes to and the rate it runs at, and whether the sound had to be converted to it.</summary>
    public string? OutputDescription
    {
        get
        {
            var output = native.OutputInfo;
            if (!output.HasDevice || output.DeviceName is not { } name) return null;
            if (!output.Running || output.NativeRate <= 0) return name;
            return $"{name} · {Kilohertz(output.NativeRate)} · {(output.Resampled ? "resampled from 48 kHz" : "not resampled")}";
        }
    }

    public double Volume
    {
        get => volume;
        set
        {
            volume = value;
            native.SetLevel((float)(volume * RunLevel));
        }
    }

    /// <summary>The level a test run plays at (0: silent). The listener's volume is multiplied by it, so that no change of the
    /// volume undoes a silent run.</summary>
    public double RunLevel
    {
        get;
        set
        {
            field = value;
            native.SetLevel((float)(volume * value));
        }
    } = 1;

    // State

    /// <summary>Works out what the screens should see from <see cref="audio"/> and <see cref="WantsPlay"/>, and says so when
    /// it has changed.</summary>
    private void Report()
    {
        EngineState? state = audio switch
        {
            Audio.Failed failed => new EngineState.Failed(failed.Message),
            Audio.Ready => WantsPlay ? new EngineState.Playing() : new EngineState.Paused(),
            Audio.Awaited when !WantsPlay => new EngineState.Paused(),
            Audio.Awaited awaited => awaited.HeardBefore ? new EngineState.Buffering() : new EngineState.Loading(),
            _ => null,
        };
        if (state is null || state == reported) return;
        reported = state;
        Delegate?.EngineDidChange(this, state);
    }

    private void Fail(string message)
    {
        audio = new Audio.Failed(message);
        WantsPlay = false;
        native.Pause();
        Report();
    }

    private void Handle(IReadOnlyList<PipelineEvent> events)
    {
        foreach (var happened in events)
        {
            if (isDisposed) return;
            trace?.Invoke(string.Create(CultureInfo.InvariantCulture, $"pipeline {happened.GetType().Name} at {native.Position:F1} s"));
            Handle(happened);
        }
    }

    private void Handle(PipelineEvent happened)
    {
        if (happened is PipelineEvent.Advanced)
        {
            if (Next is not { } upcoming || happened.Item != upcoming.Item) return;
            // The hold moves from Next to Current.
            upcoming.Captured.Retain();
            Current = upcoming;
            Next = null;
            // Whether the new song is being heard or awaited follows at once as its own event.
            audio = new Audio.Awaited(HeardBefore: false);
            reported = null;
            broker.Track(upcoming.Song.VideoId, StreamBroker.Purpose.Playing);
            broker.SetPlayhead(0, upcoming.Song.VideoId);
            Delegate?.EngineDidAdvanceToPreparedSong(this);
            return;
        }
        if (Current is not { } current || happened.Item != current.Item) return;
        switch (happened)
        {
            case PipelineEvent.Playing when audio is not Audio.Failed:
                audio = new Audio.Ready();
                Report();
                break;
            case PipelineEvent.Waiting when audio is not Audio.Failed:
                if (current.Captured.Failure is { } failure)
                {
                    Fail(failure);
                    return;
                }
                if (audio is Audio.Awaited) return;
                audio = new Audio.Awaited(HeardBefore: true);
                Report();
                break;
            case PipelineEvent.Ended:
                // The song is over and nothing is sounding: say "paused" first, then that it finished, so whoever listens can
                // start it again or move on from a known state.
                WantsPlay = false;
                if (audio is not Audio.Failed) audio = new Audio.Ready();
                Report();
                Delegate?.EngineDidFinishSong(this);
                break;
            case PipelineEvent.Failed failed:
                Fail(failed.Message);
                break;
        }
    }

    private void Watch(CapturedTrack captured) => captured.OnUpdate = () =>
    {
        // Audio already in hand keeps playing; the failure shows once the listener is waiting on more.
        if (captured.Failure is { } failure && captured == Current?.Captured && audio is Audio.Awaited) Fail(failure);
        if (captured.Failure is not null && captured == Next?.Captured) DropNext();
        // The song's loudness arrives with the player's answer, a moment after the request.
        ApplySongGains();
    };

    private void StartOutput()
    {
        outputRest?.Cancel();
        outputRest = null;
        if (isOutputRunning) return;
        isOutputRunning = native.StartOutput();
        trace?.Invoke(isOutputRunning ? "audio output started" : "audio output failed to start");
        LookAtOutput();
    }

    /// <summary>An open output keeps the computer's audio path (and its power) running for nothing. Playing again opens it in a
    /// moment.</summary>
    private void RestOutputSoon()
    {
        // A failure after the pause, or another song loaded paused, does not start the wait over.
        if (!isOutputRunning || outputRest is not null) return;
        outputRest = new CancellationTokenSource();
        _ = RestAsync(outputRest.Token);
    }

    private async Task RestAsync(CancellationToken cancel)
    {
        if (!await WaitAsync(OutputRest, cancel)) return;
        outputRest = null;
        native.StopOutput();
        isOutputRunning = false;
        trace?.Invoke("audio output rested after a pause");
    }

    private void StartPlayheadReports()
    {
        playheadReports?.Cancel();
        playheadReports = new CancellationTokenSource();
        _ = ReportPlayheadAsync(playheadReports.Token);
    }

    private async Task ReportPlayheadAsync(CancellationToken cancel)
    {
        while (await WaitAsync(TimeSpan.FromSeconds(1), cancel) && Current is { } current)
        {
            broker.SetPlayhead(native.Position, current.Song.VideoId);
            WatchOutput();
        }
    }

    /// <summary>False when what waited is no longer wanted.</summary>
    private async Task<bool> WaitAsync(TimeSpan span, CancellationToken cancel)
    {
        try
        {
            await Task.Delay(span, time, cancel);
        }
        catch (OperationCanceledException)
        {
            return false;
        }
        return !cancel.IsCancellationRequested;
    }

    /// <summary>
    /// The engine opens its output again by itself when the sound moves to another device. Should the new device not have taken
    /// it in time, the output is asked for again, so music wanted playing does not stay silent.
    /// </summary>
    private void WatchOutput()
    {
        if (isOutputRunning)
        {
            if (LookAtOutput().Running) return;
            trace?.Invoke("audio output was lost: opening it again");
        }
        isOutputRunning = native.StartOutput();
        LookAtOutput();
    }

    private OutputInfo LookAtOutput()
    {
        var output = native.OutputInfo;
        if (!output.Running) return output;
        if (heardThrough is not { } before || (before.HasDevice, before.DeviceName, before.IsOwnSpeaker, before.Reopens)
            != (output.HasDevice, output.DeviceName, output.IsOwnSpeaker, output.Reopens))
        {
            heardThrough = output;
            trace?.Invoke($"audio output: device={output.HasDevice} {output.NativeRate} Hz resampled={output.Resampled} reopened={output.Reopens}");
            OnOutputChange?.Invoke(output);
        }
        return output;
    }

    // ISoundProcessing

    public void Apply(SoundProfile profile) => native.ApplySound(profile);

    public void SetSeparation(float amount) => native.SetSeparation(separation = amount, SpeakerDegrees);

    /// <summary>The angle of the computer's own loudspeakers, once the size of its screen is known.</summary>
    public float SpeakerDegrees { get; set => native.SetSeparation(separation, field = value); } = UnknownLaptopDegrees;

    public SoundLevels TakeLevels() => native.TakeLevels();

    public SoundLoudness? Loudness => native.Loudness;

    public float[] Spectrum(int bands) => native.Spectrum(bands);

    /// <summary>Whether songs louder than the service's reference are turned down. The profile does not carry it: it is about
    /// each song, not about the sound.</summary>
    public bool IsLoudnessNormalizationEnabled
    {
        get;
        set
        {
            if (value == field) return;
            field = value;
            ApplySongGains();
        }
    }

    /// <summary>
    /// Turns a louder-than-reference song down by the amount the service reports. Quieter songs are left alone, as the service
    /// itself does: turning them up would need the limiter.
    /// </summary>
    private float GainOf(CapturedTrack captured) =>
        IsLoudnessNormalizationEnabled && captured.LoudnessDb is > 0 and var loudness ? (float)Math.Pow(10, -loudness / 20) : 1;

    private void ApplySongGains()
    {
        foreach (var loaded in new[] { Current, Next })
        {
            if (loaded is null || GainOf(loaded.Captured) is var gain && gain == loaded.Gain) continue;
            loaded.Gain = gain;
            native.SetItemGain(loaded.Item, gain);
        }
    }

    // IDownloadBackend

    public Action<DownloadEvent>? OnDownloadEvent { get; set; }
    public Action? OnDownloadHoldChange { get; set; }
    public bool IsWaitingForUnmetered { get; private set; }

    public bool IsMeteredAllowed
    {
        get;
        set
        {
            field = value;
            UpdateDownloadHold();
        }
    }

    public void StartDownloads(IReadOnlyList<string> videoIds) => broker.StartDownloads(videoIds);

    public void RemoveDownloads(IReadOnlyList<string> videoIds) => broker.RemoveDownloads(videoIds);

    private void UpdateDownloadHold()
    {
        var isHeld = network.IsMetered && !IsMeteredAllowed;
        // Without any network each download would be tried and fail, one after the other: they wait instead.
        broker.AllowsDownloads = network.IsOnline && !isHeld;
        if (isHeld == IsWaitingForUnmetered) return;
        IsWaitingForUnmetered = isHeld;
        trace?.Invoke(isHeld ? "downloads wait for a connection that is not metered" : "downloads may run");
        OnDownloadHoldChange?.Invoke();
    }

    /// <summary>"48 kHz", "44.1 kHz".</summary>
    private static string Kilohertz(double hertz) => string.Create(CultureInfo.InvariantCulture, $"{hertz / 1000:0.#} kHz");
}
