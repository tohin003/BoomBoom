# The seams between the parts (the spec of `BoomLogic/Contract.cs`, namespace `BoomBoom.Logic`)

`Contract.cs` holds exactly these types, each with a one-line comment. After that only the lead changes it. Where a
member matches one in Kotlin (`PlaybackEngine.kt`, `KeyValueStore.kt`, `Track.kt`, `Demuxer.kt`, `Engine.kt`), it means the same.

```csharp
public sealed class Observable<T>(T value) { public T Value { get; set; } public event Action<T>? Changed; }
//   Changed fires after the value is in place, and only when it differs (EqualityComparer<T>.Default).
public static class TimeProviderExtensions { public static long Now(this TimeProvider time); }  // ms since 1970

public interface IKeyValueStore {
    string? GetString(string key);  void Set(string key, string value);
    bool? GetBoolean(string key);   void Set(string key, bool value);
    long? GetLong(string key);      void Set(string key, long value);
    void Remove(string key);
}   // + public sealed class InMemoryKeyValueStore

// The engine, as the player sees it
public interface IPlaybackEngine {
    IPlaybackEngineDelegate? Delegate { get; set; }
    void Load(Song song, bool autoplay, double startAt);
    void PrepareNext(Song? song);
    void Play(); void Pause(); void Seek(double seconds); void Stop();
    double Position { get; }  double Duration { get; /* 0 until known */ }  double BufferedFraction { get; }
    string? FormatDescription { get; }   // "Opus · 141 kbps · 48 kHz"
    string? OutputDescription { get; }   // "Speakers · 48 kHz · not resampled"
    void FetchAhead(IReadOnlyList<Song> songs);
    double Volume { get; set; }          // the app's own volume, 0..1
}
public abstract record EngineState { Loading; Playing; Paused; Buffering; Failed(string Message); } // nested sealed records
public interface IPlaybackEngineDelegate {
    void EngineDidChange(IPlaybackEngine engine, EngineState state);
    void EngineDidAdvanceToPreparedSong(IPlaybackEngine engine);
    void EngineDidFinishSong(IPlaybackEngine engine);
}

// Sound. SoundProfile is BoomSound in CBoomAudio/include/BoomSound.h, field for field
public enum EqualizerMode { Graphic, Parametric }
public enum PointKind { Bell = 0, LowShelf = 1, HighShelf = 2, LowCut = 3, HighCut = 4, Notch = 5 }
public sealed record EqualizerPoint(ulong Id, PointKind Kind, bool IsEnabled, double Frequency, double Gain, double Q); // Limit = 16
public sealed record SoundProfile {   // init properties, defaults as in Swift's SoundProfile
    const int BandCount = 10; static IReadOnlyList<double> BandFrequencies; // 32 64 125 250 500 1000 2000 4000 8000 16000
    bool IsEnabled; EqualizerMode Mode; IReadOnlyList<EqualizerPoint> Points; IReadOnlyList<float> BandGains;
    float Preamp, Headroom, BassGain, TrebleGain, Boost; bool IsLimiterEnabled = true;
    float Balance, Width = 1, DeepBass, Air, Crossfeed; bool IsSpatial; bool IsFullSound;
}
public readonly record struct SoundLevels(float PeakLeft, float PeakRight, float RmsLeft, float RmsRight, float GainReduction);
public readonly record struct SoundLoudness(float Before, float After) { float Gain => After - Before; }
public interface ISoundProcessing {
    void Apply(SoundProfile profile);  SoundLevels TakeLevels();
    void SetSeparation(float amount) { }   // 0 (off)..1, for the computer's own loudspeakers
    SoundLoudness? Loudness { get; }   // null until 3 s were heard with the sound on, and in silence
    float[] Spectrum(int bands);       // 20 Hz..20 kHz, logarithmic, dB, 0 = a full-scale sine
}
public interface ISoundMath { double[] Response(SoundProfile profile, double[] frequencies); double PeakResponse(SoundProfile profile); }

// The native engine (boomengine.dll), as LiveEngine and the broker see it. Any thread.
public enum AudioCodec { Aac = 0, Opus = 1 }
public sealed record TrackInfo(AudioCodec Codec, int Timescale, double SampleRate, int Channels, long LeadIn,
    int? StatedPacketDuration, double? Duration, int PacketDuration, int? ExpectedPacketCount);
public interface ITrack : IDisposable {
    TrackInfo? Info { get; }  int HeldPackets { get; }  long HeldBytes { get; }  bool IsComplete { get; }
    double CoveredFraction { get; }  int? FirstGap(int index);  double? FirstGapAt(double seconds);
    int ContiguousEnd(int index);  bool HasReachedEnd(int index);  int PacketIndexAt(double seconds);
    double TimeOfPacket(int index);  void Seal();  void SetDuration(double seconds);  bool WriteTo(string path);
}
public sealed class DemuxException : Exception { enum Reason { Corrupt, MissingHeader, Unsupported }  Reason Kind; }
public interface IDemuxer : IDisposable { int Feed(ReadOnlySpan<byte> bytes, ITrack track); void Reset(); }
public abstract record PipelineEvent(long Item) { Playing; Advanced; Waiting; Ended; Failed(long Item, string Message); }
public sealed record OutputInfo(bool Running, bool HasDevice, string? DeviceName, int SampleRate, int NativeRate,
    bool Resampled, int Channels, int BufferFrames, long Underruns, long Frames, long SoundingFrames, long Reopens,
    bool IsOwnSpeaker = false);
//   HasDevice false: there is no output device; the engine keeps time in silence and takes one as soon as it appears.
//   IsOwnSpeaker: certainly a laptop's own loudspeakers; anything Windows leaves open is false (own_speakers.rs).
public interface INativeEngine : ISoundMath {
    ITrack CreateTrack();  ITrack? LoadTrack(string path);  IDemuxer? CreateDemuxer(string mimeType);
    bool StartOutput();  void StopOutput();
    void Load(ITrack track, long item, double seconds, bool autoplay, float gain);
    void SetNext(ITrack? track, long item, float gain);
    void Play(); void Pause(); void Seek(double seconds); void Stop();
    void SetItemGain(long item, float gain);  void SetLevel(float gain);
    double Position { get; }  OutputInfo OutputInfo { get; }
    IReadOnlyList<PipelineEvent> PollEvents(int timeoutMilliseconds);   // one background thread, waits for the first
    void SetSeparation(float amount, float degrees) { }   // 0 (off)..1, 8..30; heard only while OutputInfo.IsOwnSpeaker
    void ApplySound(SoundProfile profile);  SoundLevels TakeLevels();  SoundLoudness? Loudness { get; }  float[] Spectrum(int bands);
}

// The hidden tab. All on the UI thread.
public abstract record TabPhase { Loading; Loaded(bool HasPlayer, long AtMilliseconds); SwitchingPage; Failed(string Message); }
public interface ICaptureTab {
    TabPhase Phase { get; }  bool IsOnSongPage { get; }  bool IsSignedIn { get; }  string ActiveProfileId { get; }
    event Action<TapEvent>? EventReceived;  event Action? PhaseChanged;   // TapEvent: port of TapEvent.kt, BoomLogic/Capture/TapEvent.cs
    Task<string?> CallAsync(string expression);   // the value as JSON text, null when it failed
    void Open(string url);  void Reload();
    bool IsBusy { get; set; }    // while there is work the unseen page gets frames at full rate
}
public abstract record BackendState { Starting; Ready; Failed(string Message); }
public sealed record SessionProfile(string Id, bool IsSignedIn, bool IsActive);
public interface ISessionBackend {
    BackendState State { get; }  bool IsSignedIn { get; }  event Action? Changed;
    IReadOnlyList<SessionProfile> Profiles { get; }  int ProfileLimit { get; }
    void SwitchProfile(string id);  string? AddProfile();  Task RemoveProfileAsync(string id);
    Task DidFinishSignInAsync(string profile);  Task SignOutAsync();  void Reload();
}
public interface INetworkWatch { bool IsOnline { get; }  bool IsMetered { get; }  event Action? Changed; }
```

## The C interface of `boomengine.dll` (`Android/core/src/c_api.rs`; C# face `BoomBoom/Engine/NativeEngine.cs`)

`extern "C"`, names `boom_*`, one function for each member of `INativeEngine`, `ITrack` and `IDemuxer` above. Handles
are opaque pointers, 0 for none. Structs are `#[repr(C)]`, answers go into memory the caller gives; strings are UTF-8
with a length. No panic crosses the border.

## The stores (`BoomLogic`)

`PlayerStore`, `EqualizerStore`, `DownloadStore`, `CacheStore`, `SessionStore`, `ListeningStore`, `PlaylistIndex`,
`AppServices`: the members of the Kotlin classes by the rules of `AGENTS.md`, so that screens can be written from the
Kotlin alone: `player.State.Value.Current`, `player.Clock.State`, `player.Play(songs, startAt, source, shuffled)`,
`player.TogglePlayPause()`, `equalizer.SetGain(decibels, band)`, `session.State`. New here:

- `EqualizerStore` follows Swift: `Mode`, `Points`, `IsFullSoundEnabled`, `Meter.State.Value.Loudness`, working out points from the bands.
- `EqualizerStore.IsSeparationEnabled`, `SetSeparationEnabled(on)`: speaker separation, on from the start, for this PC and no part of a preset.
  `IsOnOwnSpeakers` false while `Output` is not null: it rests. `OutputChanged(name, isOwnSpeaker)`. `SpeakerDegrees(screenWidth)`: the angle.
- `UpdateStore` (`State`: `Idle | Checking | Available(Release) | UpToDate | Failed`, `CheckAsync(byHand)`, `Later()`), by the launch contract.
- `PlayerStore.Volume` (0..1, saved).
