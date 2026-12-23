using BoomBoom.Core;
using BoomBoom.Logic;
using Xunit;

namespace BoomBoom.Logic.Tests;

/// <summary>
/// A clock that moves only when told, in one jump: whoever slept until any moment in between wakes once, as after a computer
/// that was too busy to look.
/// </summary>
internal sealed class JumpClock : TimeProvider
{
    private readonly List<Sleeper> sleepers = [];
    private DateTimeOffset now = new(2026, 5, 9, 12, 0, 0, TimeSpan.Zero);

    public int Asleep => sleepers.Count;
    public override DateTimeOffset GetUtcNow() => now;

    public override ITimer CreateTimer(TimerCallback callback, object? state, TimeSpan dueTime, TimeSpan period)
    {
        var sleeper = new Sleeper(this, () => callback(state));
        sleeper.Change(dueTime, period);
        return sleeper;
    }

    public void Jump(double seconds)
    {
        now += TimeSpan.FromSeconds(seconds);
        var before = SynchronizationContext.Current;
        SynchronizationContext.SetSynchronizationContext(null);
        foreach (var sleeper in sleepers.Where(sleeper => sleeper.Due <= now).ToArray())
        {
            sleepers.Remove(sleeper);
            sleeper.Wake();
        }
        SynchronizationContext.SetSynchronizationContext(before);
    }

    private sealed class Sleeper(JumpClock clock, Action wake) : ITimer
    {
        public DateTimeOffset Due { get; private set; }
        public Action Wake => wake;

        public bool Change(TimeSpan dueTime, TimeSpan period)
        {
            clock.sleepers.Remove(this);
            if (dueTime == Timeout.InfiniteTimeSpan) return true;
            Due = clock.now + dueTime;
            clock.sleepers.Add(this);
            return true;
        }

        public void Dispose() => clock.sleepers.Remove(this);

        public ValueTask DisposeAsync()
        {
            Dispose();
            return ValueTask.CompletedTask;
        }
    }
}

internal sealed class FakeNetwork : INetworkWatch
{
    public bool IsOnline { get; private set; } = true;
    public bool IsMetered { get; private set; }
    public event Action? Changed;

    public void Turn(bool isOnline = true, bool isMetered = false)
    {
        (IsOnline, IsMetered) = (isOnline, isMetered);
        Changed?.Invoke();
    }
}

/// <summary>
/// A broker and a live engine on a stand-in tab whose page is loaded, a stand-in native engine, a clock that moves only when
/// told, and a data folder of its own.
/// </summary>
internal sealed class CaptureRig : IDisposable
{
    private readonly TestLoop loop;

    private CaptureRig(TestLoop loop, bool hasPlayer)
    {
        this.loop = loop;
        Tab = new FakeCaptureTab(new TabPhase.Loaded(hasPlayer, Clock.Now()));
        Cache = new AudioCache(CacheFolder, Native, Clock);
        Library = new DownloadLibrary(LibraryFolder, Native);
        Broker = new StreamBroker(Tab, Native, Cache, Library, Network, Storage, Trace.Add, Clock) { OnDownload = Downloads.Add };
    }

    public FakeNativeEngine Native { get; } = new();
    public FakeNetwork Network { get; } = new();
    public JumpClock Clock { get; } = new();
    public InMemoryKeyValueStore Storage { get; } = new();
    public FakeCaptureTab Tab { get; }
    public StreamBroker Broker { get; }
    public AudioCache Cache { get; }
    public DownloadLibrary Library { get; }
    public string Folder { get; } = Directory.CreateTempSubdirectory("boom.capture.").FullName;
    public string CacheFolder => Path.Combine(Folder, "cache");
    public string LibraryFolder => Path.Combine(Folder, "downloads");
    public List<DownloadEvent> Downloads { get; } = [];
    public List<string> Trace { get; } = [];
    public List<EngineState> States { get; } = [];
    public int Joined { get; private set; }
    public int Finished { get; private set; }

    /// <summary>Made when first asked for: most tests need the broker alone.</summary>
    public LiveEngine Engine => field ??= new LiveEngine(Broker, Native, Network, Trace.Add, Clock)
    {
        Delegate = new Listener(this), OnDownloadEvent = Downloads.Add,
    };

    public static void Run(Func<CaptureRig, Task> body, bool hasPlayer = true)
    {
        var loop = new TestLoop();
        loop.Run(async () =>
        {
            var rig = new CaptureRig(loop, hasPlayer);
            using (rig) await body(rig);
            // Each song's native memory was given back, once.
            Assert.Equal(0, rig.Native.OpenTracks);
        });
    }

    public static void Run(Action<CaptureRig> body, bool hasPlayer = true) => Run(rig =>
    {
        body(rig);
        return Task.CompletedTask;
    }, hasPlayer);

    /// <summary>Lets the broker's queued calls into the page run, then hands back what it asked since the last look.</summary>
    public List<string> Asked()
    {
        loop.RunPending();
        return Tab.TakeLog();
    }

    /// <summary>Time runs on, a quarter of a second at a time.</summary>
    public void Pass(double seconds)
    {
        for (var left = seconds; left > 0; left -= 0.25)
        {
            Clock.Jump(Math.Min(0.25, left));
            loop.RunPending();
        }
    }

    /// <summary>Waits for the engine's events, the files, and what follows from them.</summary>
    public async Task SettleAsync()
    {
        await Native.SettledAsync();
        loop.RunPending();
        await Cache.UsedBytesAsync();
        await Library.RemoveAsync([]);
        loop.RunPending();
    }

    /// <summary>From now on the page delivers each song whole as soon as it is asked for it.</summary>
    public void ServeSongs(int seconds = 30, int bitrate = 141_000) => Tab.OnLoad = (token, videoId) =>
    {
        Tab.Player(token, videoId, seconds, bitrate: bitrate);
        Tab.Buffer(token, 1);
        Tab.Append(token, 1, FakeStream.Song(seconds));
        Tab.End(token, 1);
    };

    public void Dispose()
    {
        Engine.Dispose();
        Broker.Dispose();
        Native.EndWait();
        Task.WaitAll(Cache.UsedBytesAsync(), Library.RemoveAsync([]));
        Directory.Delete(Folder, recursive: true);
    }

    private sealed class Listener(CaptureRig rig) : IPlaybackEngineDelegate
    {
        public void EngineDidChange(IPlaybackEngine engine, EngineState state) => rig.States.Add(state);
        public void EngineDidAdvanceToPreparedSong(IPlaybackEngine engine) => rig.Joined++;
        public void EngineDidFinishSong(IPlaybackEngine engine) => rig.Finished++;
    }
}
