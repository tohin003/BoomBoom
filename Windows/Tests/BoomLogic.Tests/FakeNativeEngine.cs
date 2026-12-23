using System.Buffers.Binary;
using System.Diagnostics;
using BoomBoom.Logic;

namespace BoomBoom.Logic.Tests;

/// <summary>
/// Small streams in a made-up format with the parts that matter to the broker: a header that may state the song's length, and
/// fragments of numbered packets (48 kHz, 1024 units a packet, four bytes each). They may be cut anywhere.
/// </summary>
internal static class FakeStream
{
    public const int PacketDuration = 1024;

    public static byte[] Header(int seconds = 0) => Box('H', [.. Number(seconds)]);
    public static byte[] Fragment(int first, int count) => Box('F', [.. Number(first), .. Number(count), .. new byte[count * 4]]);

    /// <summary>A whole song of this length.</summary>
    public static byte[] Song(int seconds) => [.. Header(seconds), .. Fragment(0, PacketsIn(seconds))];
    public static int PacketsIn(double seconds) => (int)Math.Round(seconds * 48_000 / PacketDuration);

    private static byte[] Number(int value)
    {
        var bytes = new byte[4];
        BinaryPrimitives.WriteInt32BigEndian(bytes, value);
        return bytes;
    }

    private static byte[] Box(char kind, byte[] body) => [.. Number(5 + body.Length), (byte)kind, .. body];
}

/// <summary>A packet store that counts as track.rs does; its file is a line of numbers and the packets' bytes.</summary>
internal sealed class FakeTrack(FakeNativeEngine engine) : ITrack
{
    private const int Timescale = 48_000;
    private readonly SortedSet<int> held = [];
    private AudioCodec? codec;
    private double? stated;
    private bool isSealed;

    public bool IsDisposed { get; private set; }

    private int? Expected => isSealed && held.Count > 0 ? held.Max + 1
        : codec is not null && stated is { } seconds ? Math.Max(1, FakeStream.PacketsIn(seconds)) : null;

    /// <summary>The stated length may round one packet past what the stream really has.</summary>
    private int? Needed => Expected is { } count ? isSealed ? count : Math.Max(1, count - 1) : null;

    public TrackInfo? Info => codec is { } kind
        ? new TrackInfo(kind, Timescale, Timescale, 2, 0, null, stated ?? (Expected is { } count ? TimeOfPacket(count) : null),
            FakeStream.PacketDuration, Expected)
        : null;

    public int HeldPackets => held.Count;
    public long HeldBytes => held.Count * 4L;
    public bool IsComplete => Needed is { } count && Missing(0, count) is null;
    public double CoveredFraction => Expected is { } count ? Math.Min(1, (double)held.Count / count) : 0;

    public int? FirstGap(int index)
    {
        if (Needed is not { } count) return held.Contains(0) ? null : 0;
        var start = Math.Min(index, count);
        return Missing(start, count) ?? Missing(0, start);
    }

    public double? FirstGapAt(double seconds) => FirstGap(PacketIndexAt(seconds)) is { } gap ? TimeOfPacket(gap) : null;
    public int ContiguousEnd(int index) => Missing(index, int.MaxValue) ?? int.MaxValue;
    public bool HasReachedEnd(int index) => index >= Expected;
    public int PacketIndexAt(double seconds) => (int)(Math.Max(0, seconds) * Timescale / FakeStream.PacketDuration);
    public double TimeOfPacket(int index) => (double)index * FakeStream.PacketDuration / Timescale;
    public void Seal() => isSealed = held.Count > 0;
    public void SetDuration(double seconds) => stated ??= seconds;
    public bool Holds(double seconds) => held.Contains(PacketIndexAt(seconds));

    public void Describe(AudioCodec kind, int seconds)
    {
        codec = kind;
        if (seconds > 0) stated = seconds;
    }

    public void Add(int first, int count) => held.UnionWith(Enumerable.Range(first, count));

    public bool WriteTo(string path)
    {
        ObjectDisposedException.ThrowIf(IsDisposed, this);
        if (engine.IsDiskFull || !IsComplete) return false;
        File.WriteAllBytes(path, [.. System.Text.Encoding.ASCII.GetBytes($"FAKE {(int)codec!} {held.Count}\n"), .. new byte[held.Count * 4]]);
        return true;
    }

    public static FakeTrack? Read(FakeNativeEngine engine, string path)
    {
        var bytes = File.ReadAllBytes(path);
        var words = System.Text.Encoding.ASCII.GetString(bytes, 0, Math.Max(0, Array.IndexOf(bytes, (byte)'\n'))).Split(' ');
        if (words is not ["FAKE", var kind, var count] || bytes.Length != words.Sum(w => w.Length) + 3 + int.Parse(count) * 4) return null;
        var track = new FakeTrack(engine);
        track.Describe((AudioCodec)int.Parse(kind), 0);
        track.Add(0, int.Parse(count));
        track.Seal();
        return track;
    }

    public void Dispose()
    {
        if (IsDisposed) throw new InvalidOperationException("A track was let go of twice.");
        IsDisposed = true;
        engine.Count(-1);
    }

    private int? Missing(int from, int to)
    {
        for (var index = from; index < to; index++)
        {
            if (!held.Contains(index)) return index;
        }
        return null;
    }
}

internal sealed class FakeDemuxer(AudioCodec codec) : IDemuxer
{
    private byte[] waiting = [];
    private int? seconds;

    public int Feed(ReadOnlySpan<byte> bytes, ITrack track)
    {
        waiting = [.. waiting, .. bytes];
        var store = (FakeTrack)track;
        var before = store.HeldPackets;
        while (waiting.Length >= 5)
        {
            var length = BinaryPrimitives.ReadInt32BigEndian(waiting);
            if (length < 5) throw new DemuxException(DemuxException.Reason.Corrupt);
            if (waiting.Length < length) break;
            var body = waiting.AsSpan(5, length - 5);
            if (waiting[4] == 'H')
            {
                seconds = BinaryPrimitives.ReadInt32BigEndian(body);
                store.Describe(codec, seconds.Value);
            }
            else
            {
                if (seconds is null) throw new DemuxException(DemuxException.Reason.MissingHeader);
                store.Add(BinaryPrimitives.ReadInt32BigEndian(body), BinaryPrimitives.ReadInt32BigEndian(body[4..]));
            }
            waiting = waiting[length..];
        }
        return store.HeldPackets - before;
    }

    public void Reset() => waiting = [];
    public void Dispose() { }
}

/// <summary>
/// The native engine without sound. It says "playing" or "waiting" by whether the song's audio at the listener's place is in
/// hand, when it is told to play and when the test asks it to look again; the test says when a song ends or is joined on.
/// </summary>
internal sealed class FakeNativeEngine : INativeEngine
{
    private readonly ManagedSoundMath math = new();
    private readonly object gate = new();
    private readonly List<PipelineEvent> queued = [];
    private readonly List<TaskCompletionSource> settling = [];
    private bool isPollerWaiting;
    private bool isClosed;
    private int openTracks;

    /// <summary>What was asked of the engine, in order: "load 1 at 0", "play", "start output".</summary>
    public List<string> Calls { get; } = [];
    /// <summary>Tracks made and not yet let go of.</summary>
    public int OpenTracks => openTracks;
    internal void Count(int tracks) => Interlocked.Add(ref openTracks, tracks);
    public bool IsDiskFull { get; set; }
    public bool RefusesOutput { get; set; }
    public (FakeTrack Track, long Item)? Now { get; private set; }
    public (FakeTrack Track, long Item)? Next { get; private set; }
    public bool IsPlaying { get; private set; }
    public double Position { get; set; }
    public float Level { get; private set; } = 1;
    public Dictionary<long, float> Gains { get; } = [];
    public (float Amount, float Degrees)? Separation { get; private set; }
    public int EventsReadAt { get; private set; }
    public Thread? Poller { get; private set; }
    public OutputInfo OutputInfo { get; set; } = new(false, true, "Speakers", 48_000, 48_000, false, 2, 480, 0, 0, 0, 0);

    public ITrack CreateTrack()
    {
        Count(1);
        return new FakeTrack(this);
    }

    public ITrack? LoadTrack(string path)
    {
        if (FakeTrack.Read(this, path) is not { } track) return null;
        Count(1);
        return track;
    }

    public IDemuxer? CreateDemuxer(string mimeType) =>
        mimeType.Contains("opus") ? new FakeDemuxer(AudioCodec.Opus) : mimeType.Contains("mp4a") ? new FakeDemuxer(AudioCodec.Aac) : null;

    public bool StartOutput()
    {
        Calls.Add("start output");
        OutputInfo = OutputInfo with { Running = !RefusesOutput };
        return !RefusesOutput;
    }

    public void StopOutput()
    {
        Calls.Add("stop output");
        OutputInfo = OutputInfo with { Running = false };
    }

    public void Load(ITrack track, long item, double seconds, bool autoplay, float gain)
    {
        Calls.Add($"load {item} at {seconds}");
        (Now, Next, Position, IsPlaying) = (((FakeTrack)track, item), null, seconds, autoplay);
        Gains[item] = gain;
        Look();
    }

    public void SetNext(ITrack? track, long item, float gain)
    {
        Next = track is null ? null : ((FakeTrack)track, item);
        if (track is not null) Gains[item] = gain;
    }

    public void Play()
    {
        Calls.Add("play");
        IsPlaying = true;
        Look();
    }

    public void Pause()
    {
        Calls.Add("pause");
        IsPlaying = false;
    }

    public void Seek(double seconds)
    {
        Calls.Add($"seek {seconds}");
        Position = seconds;
        Look();
    }

    public void Stop()
    {
        Calls.Add("stop");
        (Now, Next, IsPlaying) = (null, null, false);
    }

    /// <summary>Says how it stands with the audio at the listener's place, as the pipeline does by itself.</summary>
    public void Look()
    {
        if (!IsPlaying || Now is not { } now) return;
        Say(now.Track.Holds(Position) ? new PipelineEvent.Playing(now.Item) : new PipelineEvent.Waiting(now.Item));
    }

    /// <summary>The song ran out: the prepared one is joined on, or everything has ended.</summary>
    public void ReachEnd()
    {
        if (Now is not { } now) return;
        if (Next is not { } next)
        {
            IsPlaying = false;
            Position = now.Track.Info?.Duration ?? 0;
            Say(new PipelineEvent.Ended(now.Item));
            return;
        }
        (Now, Next, Position) = (next, null, 0);
        Say(new PipelineEvent.Advanced(next.Item));
        Look();
    }

    public void Say(PipelineEvent happened)
    {
        lock (gate)
        {
            queued.Add(happened);
            Monitor.PulseAll(gate);
        }
    }

    public IReadOnlyList<PipelineEvent> PollEvents(int timeoutMilliseconds)
    {
        lock (gate)
        {
            Poller = Thread.CurrentThread;
            EventsReadAt++;
            var waited = Stopwatch.StartNew();
            while (queued.Count == 0 && !isClosed && waited.ElapsedMilliseconds < timeoutMilliseconds)
            {
                isPollerWaiting = true;
                settling.ForEach(waiter => waiter.TrySetResult());
                settling.Clear();
                Monitor.Wait(gate, (int)Math.Max(1, timeoutMilliseconds - waited.ElapsedMilliseconds));
            }
            isPollerWaiting = false;
            PipelineEvent[] taken = [.. queued];
            queued.Clear();
            return taken;
        }
    }

    /// <summary>Done once everything said so far has been handed over.</summary>
    public Task SettledAsync()
    {
        lock (gate)
        {
            if (queued.Count == 0 && (isPollerWaiting || isClosed || Poller is null)) return Task.CompletedTask;
            var waiter = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            settling.Add(waiter);
            return waiter.Task;
        }
    }

    /// <summary>The wait of the events' thread comes to its end, as it does by itself after a while.</summary>
    public void EndWait()
    {
        lock (gate)
        {
            isClosed = true;
            Monitor.PulseAll(gate);
        }
    }

    public void SetItemGain(long item, float gain) => Gains[item] = gain;
    public void SetLevel(float gain) => Level = gain;
    public void ApplySound(SoundProfile profile) => Sound = profile;
    public SoundProfile? Sound { get; private set; }
    public void SetSeparation(float amount, float degrees) => Separation = (amount, degrees);
    public SoundLevels TakeLevels() => default;
    public SoundLoudness? Loudness => null;
    public float[] Spectrum(int bands) => new float[bands];
    public double[] Response(SoundProfile profile, double[] frequencies) => math.Response(profile, frequencies);
    public double PeakResponse(SoundProfile profile) => math.PeakResponse(profile);
}
