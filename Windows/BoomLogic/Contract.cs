using BoomBoom.Core;

namespace BoomBoom.Logic;

/// <summary>A value a screen can follow. <see cref="Changed"/> fires after the value is in place, and only when it differs.</summary>
public sealed class Observable<T>(T value)
{
    private T current = value;

    public T Value
    {
        get => current;
        set
        {
            if (EqualityComparer<T>.Default.Equals(current, value)) return;
            current = value;
            Changed?.Invoke(value);
        }
    }

    public event Action<T>? Changed;

    /// <summary>False while nobody listens, so that a value nobody shows need not be kept up to the moment.</summary>
    internal bool HasObservers => Changed is not null;
}

/// <summary>The one unit the stores use for moments in time.</summary>
public static class TimeProviderExtensions
{
    /// <summary>Milliseconds since 1970.</summary>
    public static long Now(this TimeProvider time) => time.GetUtcNow().ToUnixTimeMilliseconds();
}

/// <summary>Where the stores keep small saved values. A getter returns null when the key holds nothing, or a value of another type.</summary>
public interface IKeyValueStore
{
    string? GetString(string key);
    void Set(string key, string value);
    bool? GetBoolean(string key);
    void Set(string key, bool value);
    long? GetLong(string key);
    void Set(string key, long value);
    void Remove(string key);
}

/// <summary>Keeps everything in memory. For tests and previews.</summary>
public sealed class InMemoryKeyValueStore : IKeyValueStore
{
    private readonly Dictionary<string, object> values = [];

    public string? GetString(string key) => values.GetValueOrDefault(key) as string;
    public void Set(string key, string value) => values[key] = value;
    public bool? GetBoolean(string key) => values.GetValueOrDefault(key) as bool?;
    public void Set(string key, bool value) => values[key] = value;
    public long? GetLong(string key) => values.GetValueOrDefault(key) as long?;
    public void Set(string key, long value) => values[key] = value;
    public void Remove(string key) => values.Remove(key);
}

// The engine, as the player sees it

/// <summary>What the player needs from the thing that makes sound. Everything is called on the one thread the stores live on.</summary>
public interface IPlaybackEngine
{
    IPlaybackEngineDelegate? Delegate { get; set; }

    /// <summary>Starts on a new song, dropping whatever was playing. <paramref name="startAt"/> is seconds into the song.</summary>
    void Load(Song song, bool autoplay, double startAt);

    /// <summary>Says which song comes next, so it can be fetched ahead and joined on without a gap. Null: nothing follows.</summary>
    void PrepareNext(Song? song);

    void Play();
    void Pause();
    void Seek(double seconds);

    /// <summary>Stops and lets go of everything.</summary>
    void Stop();

    /// <summary>Seconds into the current song, as heard now.</summary>
    double Position { get; }

    /// <summary>The current song's length in seconds, 0 until known.</summary>
    double Duration { get; }

    /// <summary>How much of the current song is in hand, 0...1.</summary>
    double BufferedFraction { get; }

    /// <summary>The audio format being heard: "Opus · 141 kbps · 48 kHz". Null when not known.</summary>
    string? FormatDescription { get; }

    /// <summary>Where the sound is going: "Speakers · 48 kHz · not resampled". Null when unknown.</summary>
    string? OutputDescription { get; }

    /// <summary>The songs that follow the next one, nearest first, so their audio can be fetched ahead.</summary>
    void FetchAhead(IReadOnlyList<Song> songs);

    /// <summary>The app's own volume, 0...1.</summary>
    double Volume { get; set; }
}

/// <summary>What the engine is doing with the current song.</summary>
public abstract record EngineState
{
    private EngineState() { }

    public sealed record Loading : EngineState;
    public sealed record Playing : EngineState;
    public sealed record Paused : EngineState;
    public sealed record Buffering : EngineState;
    public sealed record Failed(string Message) : EngineState;
}

/// <summary>What the engine tells the player.</summary>
public interface IPlaybackEngineDelegate
{
    void EngineDidChange(IPlaybackEngine engine, EngineState state);

    /// <summary>The song given to <see cref="IPlaybackEngine.PrepareNext"/> has started (joined on without a gap).</summary>
    void EngineDidAdvanceToPreparedSong(IPlaybackEngine engine);

    /// <summary>The current song ended and nothing was prepared to follow it.</summary>
    void EngineDidFinishSong(IPlaybackEngine engine);
}

// Sound

/// <summary>Whether the ten bands or the points shape the sound.</summary>
public enum EqualizerMode { Graphic, Parametric }

/// <summary>What one point of the parametric equaliser does (BoomPointKind).</summary>
public enum PointKind { Bell = 0, LowShelf = 1, HighShelf = 2, LowCut = 3, HighCut = 4, Notch = 5 }

/// <summary>One point of the parametric equaliser: hertz, decibels, and how sharp it is.</summary>
public sealed record EqualizerPoint(ulong Id, PointKind Kind, bool IsEnabled, double Frequency, double Gain, double Q)
{
    /// <summary>The most points that count.</summary>
    public const int Limit = 16;
}

/// <summary>The whole sound: BoomSound in CBoomAudio/include/BoomSound.h, field for field.</summary>
public sealed record SoundProfile
{
    public const int BandCount = 10;

    /// <summary>The bands' centre frequencies in hertz.</summary>
    public static IReadOnlyList<double> BandFrequencies { get; } = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];

    /// <summary>Off: the audio passes untouched.</summary>
    public bool IsEnabled { get; init; }

    /// <summary>Whether the bands or the points shape the sound. Everything else applies in both modes.</summary>
    public EqualizerMode Mode { get; init; } = EqualizerMode.Graphic;

    /// <summary>The parametric equaliser. At most <see cref="EqualizerPoint.Limit"/> of them count.</summary>
    public IReadOnlyList<EqualizerPoint> Points { get; init; } = [];

    /// <summary>Decibels per band, in the order of <see cref="BandFrequencies"/>.</summary>
    public IReadOnlyList<float> BandGains { get; init; } = new float[BandCount];

    /// <summary>Decibels applied to the whole signal.</summary>
    public float Preamp { get; init; }

    /// <summary>Decibels the level is lowered to leave the bands room.</summary>
    public float Headroom { get; init; }

    /// <summary>A low shelf at 100 Hz, in decibels.</summary>
    public float BassGain { get; init; }

    /// <summary>A high shelf at 10 kHz, in decibels.</summary>
    public float TrebleGain { get; init; }

    /// <summary>The amplifier: decibels added ahead of the limiter.</summary>
    public float Boost { get; init; }

    /// <summary>How peaks are kept under full scale: turned down ahead of time (on), or rounded off as they come (off).</summary>
    public bool IsLimiterEnabled { get; init; } = true;

    /// <summary>-1 (left only) ... 0 ... +1 (right only).</summary>
    public float Balance { get; init; }

    /// <summary>0 (mono) ... 1 (as recorded) ... 2 (wide).</summary>
    public float Width { get; init; } = 1;

    /// <summary>0 (off) ... 1: adds harmonics of the lowest notes.</summary>
    public float DeepBass { get; init; }

    /// <summary>0 (off) ... 1: adds a little harmonic content to the top octave.</summary>
    public float Air { get; init; }

    /// <summary>0 (off) ... 1: for headphones, feeds a little of each side to the other.</summary>
    public float Crossfeed { get; init; }

    /// <summary>For headphones: the two sides are heard as two loudspeakers in front of the listener.</summary>
    public bool IsSpatial { get; init; }

    /// <summary>The app's own sound: a fuller voice and more level. Applies with <see cref="IsEnabled"/> off, too.</summary>
    public bool IsFullSound { get; init; }
}

/// <summary>What the meters show since they were last read.</summary>
public readonly record struct SoundLevels(float PeakLeft, float PeakRight, float RmsLeft, float RmsRight, float GainReduction);

/// <summary>Loudness of the last three seconds in LUFS, without and with the amplifier.</summary>
public readonly record struct SoundLoudness(float Before, float After)
{
    public float Gain => After - Before;
}

/// <summary>The running sound processor, as the equaliser store sees it.</summary>
public interface ISoundProcessing
{
    void Apply(SoundProfile profile);

    /// <summary>Speaker separation, 0 (off) ... 1: keeps left and right apart on the computer's own loudspeakers.</summary>
    void SetSeparation(float amount) { }

    SoundLevels TakeLevels();

    /// <summary>Null until 3 seconds were heard with the sound on, and in silence.</summary>
    SoundLoudness? Loudness { get; }

    /// <summary>20 Hz to 20 kHz, logarithmic, in decibels; 0 is a full-scale sine.</summary>
    float[] Spectrum(int bands);
}

/// <summary>The curve a screen draws, by the arithmetic the audio goes through.</summary>
public interface ISoundMath
{
    double[] Response(SoundProfile profile, double[] frequencies);
    double PeakResponse(SoundProfile profile);
}

// The native engine (boomengine.dll), as LiveEngine and the broker see it. Any thread.

/// <summary>The two codecs the page's player hands over.</summary>
public enum AudioCodec { Aac = 0, Opus = 1 }

/// <summary>What a track's header says about it.</summary>
public sealed record TrackInfo(AudioCodec Codec, int Timescale, double SampleRate, int Channels, long LeadIn,
    int? StatedPacketDuration, double? Duration, int PacketDuration, int? ExpectedPacketCount);

/// <summary>One song's packets, filled by a demuxer and played by the engine.</summary>
public interface ITrack : IDisposable
{
    TrackInfo? Info { get; }
    int HeldPackets { get; }
    long HeldBytes { get; }
    bool IsComplete { get; }
    double CoveredFraction { get; }
    int? FirstGap(int index);
    double? FirstGapAt(double seconds);
    int ContiguousEnd(int index);
    bool HasReachedEnd(int index);
    int PacketIndexAt(double seconds);
    double TimeOfPacket(int index);
    void Seal();
    void SetDuration(double seconds);
    bool WriteTo(string path);
}

/// <summary>Bytes that are no stream this engine reads.</summary>
public sealed class DemuxException(DemuxException.Reason kind) : Exception(kind.ToString())
{
    public enum Reason { Corrupt, MissingHeader, Unsupported }

    public Reason Kind { get; } = kind;
}

/// <summary>Takes a stream apart into a track's packets.</summary>
public interface IDemuxer : IDisposable
{
    /// <summary>Returns how many packets came out. Throws <see cref="DemuxException"/>.</summary>
    int Feed(ReadOnlySpan<byte> bytes, ITrack track);
    void Reset();
}

/// <summary>What the playback pipeline reports, about the item it was loaded with.</summary>
public abstract record PipelineEvent(long Item)
{
    public sealed record Playing(long Item) : PipelineEvent(Item);
    public sealed record Advanced(long Item) : PipelineEvent(Item);
    public sealed record Waiting(long Item) : PipelineEvent(Item);
    public sealed record Ended(long Item) : PipelineEvent(Item);
    public sealed record Failed(long Item, string Message) : PipelineEvent(Item);
}

/// <summary>
/// The sound output now. <c>HasDevice</c> false: there is no output device; the engine keeps time in silence and takes one
/// as soon as it appears. <c>IsOwnSpeaker</c>: the sound goes to the computer's own loudspeakers.
/// </summary>
public sealed record OutputInfo(bool Running, bool HasDevice, string? DeviceName, int SampleRate, int NativeRate,
    bool Resampled, int Channels, int BufferFrames, long Underruns, long Frames, long SoundingFrames, long Reopens,
    bool IsOwnSpeaker = false);

/// <summary>The native engine: tracks, demuxers, the pipeline, the output and the sound processor.</summary>
public interface INativeEngine : ISoundMath
{
    ITrack CreateTrack();
    ITrack? LoadTrack(string path);
    IDemuxer? CreateDemuxer(string mimeType);
    bool StartOutput();
    void StopOutput();
    void Load(ITrack track, long item, double seconds, bool autoplay, float gain);
    void SetNext(ITrack? track, long item, float gain);
    void Play();
    void Pause();
    void Seek(double seconds);
    void Stop();
    void SetItemGain(long item, float gain);
    void SetLevel(float gain);
    double Position { get; }
    OutputInfo OutputInfo { get; }

    /// <summary>For one background thread: waits for the first event, at most this long.</summary>
    IReadOnlyList<PipelineEvent> PollEvents(int timeoutMilliseconds);

    void ApplySound(SoundProfile profile);

    /// <summary>Speaker separation, 0 (off) ... 1, for loudspeakers this many degrees to each side of the listener.</summary>
    void SetSeparation(float amount, float degrees) { }

    SoundLevels TakeLevels();
    SoundLoudness? Loudness { get; }
    float[] Spectrum(int bands);
}

// The hidden tab. All on the UI thread.

/// <summary>Where the hidden tab is with its page.</summary>
public abstract record TabPhase
{
    private TabPhase() { }

    public sealed record Loading : TabPhase;
    public sealed record Loaded(bool HasPlayer, long AtMilliseconds) : TabPhase;

    /// <summary>The broker is opening a song's own page in the tab.</summary>
    public sealed record SwitchingPage : TabPhase;

    public sealed record Failed(string Message) : TabPhase;
}

/// <summary>The hidden browser tab, as the capture broker sees it.</summary>
public interface ICaptureTab
{
    TabPhase Phase { get; }
    bool IsOnSongPage { get; }
    bool IsSignedIn { get; }
    string ActiveProfileId { get; }
    event Action<TapEvent>? EventReceived;
    event Action? PhaseChanged;

    /// <summary>The value as JSON text, null when it failed.</summary>
    Task<string?> CallAsync(string expression);

    void Open(string url);
    void Reload();

    /// <summary>While there is work the unseen page gets frames at full rate.</summary>
    bool IsBusy { get; set; }
}

/// <summary>Whether the service can be reached through the hidden tab.</summary>
public abstract record BackendState
{
    private BackendState() { }

    public sealed record Starting : BackendState;
    public sealed record Ready : BackendState;
    public sealed record Failed(string Message) : BackendState;
}

/// <summary>One signed-in (or empty) browser profile.</summary>
public sealed record SessionProfile(string Id, bool IsSignedIn, bool IsActive);

/// <summary>The hidden tab's sign-ins, as the session store sees them.</summary>
public interface ISessionBackend
{
    BackendState State { get; }
    bool IsSignedIn { get; }
    event Action? Changed;
    IReadOnlyList<SessionProfile> Profiles { get; }
    int ProfileLimit { get; }
    void SwitchProfile(string id);
    string? AddProfile();
    Task RemoveProfileAsync(string id);
    Task DidFinishSignInAsync(string profile);
    Task SignOutAsync();
    void Reload();
}

/// <summary>What the computer knows of its connection.</summary>
public interface INetworkWatch
{
    bool IsOnline { get; }
    bool IsMetered { get; }
    event Action? Changed;
}
