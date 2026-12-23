using BoomBoom.Core;
using BoomBoom.Logic;
using Xunit;

namespace BoomBoom.Logic.Tests;

/// <summary>The live engine on a stand-in native engine: what the player hears of it, and when it rests.</summary>
public class LiveEngineTests
{
    private static readonly Song A = new("aaaaaaaaaaa", "A", Duration: 30), B = new("bbbbbbbbbbb", "B", Duration: 30);

    private static List<string> StatesOf(CaptureRig rig)
    {
        List<string> names = [.. rig.States.Select(state => state.GetType().Name)];
        rig.States.Clear();
        return names;
    }

    private static async Task Keep(CaptureRig rig, params Song[] songs)
    {
        rig.ServeSongs();
        rig.Broker.StartDownloads([.. songs.Select(song => song.VideoId)]);
        rig.Pass(1 + songs.Length * 2);
        await rig.SettleAsync();
        Assert.Equal(songs.Length, rig.Downloads.OfType<DownloadEvent.Finished>().Count());
        rig.Tab.OnLoad = null;
        // Out of the memory, so that it is the file that plays.
        for (var i = 0; i < 12; i++) rig.Broker.Track($"filler{i:D5}", StreamBroker.Purpose.Playing);
        rig.Broker.Track("filler00011", StreamBroker.Purpose.Playing).Failure = "gone";
        rig.Asked();
    }

    [Fact]
    public void AKeptSongPlaysWithNoNetworkAndNoTab() => CaptureRig.Run(async rig =>
    {
        await Keep(rig, A, B);
        rig.Network.Turn(isOnline: false);
        rig.Tab.Turn(new TabPhase.Failed("No connection."));
        rig.Asked();
        rig.Engine.Load(A, autoplay: true, startAt: 0);
        rig.Engine.PrepareNext(B);
        await rig.SettleAsync();
        Assert.Equal(["Loading", "Playing"], StatesOf(rig));
        Assert.True(rig.Native.Now!.Value.Track.IsComplete);
        Assert.Equal((1, 30.0), (rig.Engine.BufferedFraction, Math.Round(rig.Engine.Duration, 1)));
        rig.Native.ReachEnd();
        await rig.SettleAsync();
        Assert.Equal((1, 0), (rig.Joined, rig.Finished));
        rig.Pass(5);
        Assert.DoesNotContain(rig.Asked(), line => line != "held false");
    });

    [Fact]
    public void AFetchedSongLoadsPlaysWaitsAndPlaysOn() => CaptureRig.Run(async rig =>
    {
        rig.Engine.Load(A, autoplay: true, startAt: 0);
        await rig.SettleAsync();
        Assert.Equal(["Loading"], StatesOf(rig));
        rig.Asked();
        var token = rig.Tab.Token(1);
        rig.Tab.Player(token, A.VideoId, 30, bitrate: 141_000);
        rig.Tab.Buffer(token, 1, "audio/webm; codecs=\\\"opus\\\"");
        rig.Tab.Append(token, 1, [.. FakeStream.Header(30), .. FakeStream.Fragment(0, 40)]);
        Assert.Equal("Opus · 141 kbps · 48 kHz", rig.Engine.FormatDescription);
        Assert.Equal("Speakers · 48 kHz · not resampled", rig.Engine.OutputDescription);
        rig.Native.Look();
        rig.Native.Position = 5;
        rig.Native.Look();
        await rig.SettleAsync();
        Assert.Equal(["Playing", "Buffering"], StatesOf(rig));
        rig.Tab.Append(token, 1, FakeStream.Fragment(40, 1366));
        rig.Native.Look();
        await rig.SettleAsync();
        Assert.Equal(["Playing"], StatesOf(rig));
        // Measured from the bytes in hand now: four a packet.
        Assert.Equal("Opus · 2 kbps · 48 kHz", rig.Engine.FormatDescription);
    });

    [Fact]
    public void AFailureShowsOnlyOnceTheListenerWaitsOnMore() => CaptureRig.Run(async rig =>
    {
        rig.Engine.Load(A, autoplay: true, startAt: 0);
        rig.Asked();
        var token = rig.Tab.Token(1);
        rig.Tab.Player(token, A.VideoId, 30);
        rig.Tab.Buffer(token, 1);
        rig.Tab.Append(token, 1, [.. FakeStream.Header(30), .. FakeStream.Fragment(0, 500)]);
        rig.Native.Look();
        await rig.SettleAsync();
        rig.Tab.Post("""{"t":"unsupported","reason":"no"}""");
        Assert.Equal(["Loading", "Playing"], StatesOf(rig));
        rig.Native.Position = 20;
        rig.Native.Look();
        await rig.SettleAsync();
        Assert.IsType<EngineState.Failed>(Assert.Single(rig.States));
        Assert.False(rig.Native.IsPlaying);
        rig.Engine.Play();
        Assert.False(rig.Native.IsPlaying);
        // The listener tries again: a fresh fetch.
        rig.States.Clear();
        rig.Engine.Load(A, autoplay: true, startAt: 20);
        Assert.Equal(["Loading"], StatesOf(rig));
        Assert.Contains($"load T2 {A.VideoId}", rig.Asked());
    });

    [Fact]
    public void ANextSongThatFailsIsNotJoinedOn() => CaptureRig.Run(async rig =>
    {
        await Keep(rig, A);
        rig.Engine.Load(A, autoplay: true, startAt: 0);
        rig.Engine.PrepareNext(B);
        Assert.NotNull(rig.Native.Next);
        var log = rig.Asked();
        var job = log.Last(line => line.StartsWith("load", StringComparison.Ordinal)).Split(' ')[1];
        rig.Tab.Player(rig.Tab.Token(int.Parse(job[1..])), B.VideoId, 30, status: "UNPLAYABLE");
        Assert.Null(rig.Native.Next);
        rig.Native.ReachEnd();
        await rig.SettleAsync();
        Assert.Equal((0, 1), (rig.Joined, rig.Finished));
        Assert.Equal("Paused", StatesOf(rig)[^1]);
    });

    /// <summary>What the native engine still says about a song that was replaced has no say in the new one.</summary>
    [Fact]
    public void EventsOfAnOlderSongAreIgnored() => CaptureRig.Run(async rig =>
    {
        await Keep(rig, A);
        rig.Engine.Load(A, autoplay: true, startAt: 0);
        var old = rig.Native.Now!.Value.Item;
        rig.Engine.Load(B, autoplay: true, startAt: 0);
        rig.Native.Say(new PipelineEvent.Ended(old));
        rig.Native.Say(new PipelineEvent.Failed(old, "no"));
        rig.Native.Say(new PipelineEvent.Advanced(old));
        await rig.SettleAsync();
        Assert.Equal(["Loading", "Loading"], StatesOf(rig));
        Assert.Equal((0, 0), (rig.Joined, rig.Finished));
    });

    [Fact]
    public void ASongPausedWhileItLoadsLetsTheEngineSleepAndPlaysLater() => CaptureRig.Run(async rig =>
    {
        rig.Engine.Load(A, autoplay: true, startAt: 0);
        Assert.True(rig.Native.OutputInfo.Running);
        rig.Engine.Pause();
        rig.Pass(59);
        Assert.True(rig.Native.OutputInfo.Running);
        rig.Pass(1.5);
        Assert.False(rig.Native.OutputInfo.Running);
        rig.ServeSongs();
        rig.Broker.Track(A.VideoId, StreamBroker.Purpose.Playing);
        rig.Pass(60);
        Assert.False(rig.Native.OutputInfo.Running, "audio that arrives does not start it");
        rig.Engine.Load(A, autoplay: false, startAt: 0);
        rig.Engine.Seek(3);
        rig.Engine.Play();
        Assert.True(rig.Native.OutputInfo.Running);
        await rig.SettleAsync();
        Assert.Equal(3, rig.Engine.Position);
        rig.Engine.Stop();
        rig.Pass(61);
        Assert.False(rig.Native.OutputInfo.Running);
    });

    [Fact]
    public void TheEndOfTheQueueLetsItSleep() => CaptureRig.Run(async rig =>
    {
        await Keep(rig, A);
        rig.Engine.Load(A, autoplay: true, startAt: 28);
        rig.Native.ReachEnd();
        await rig.SettleAsync();
        Assert.Equal((1, 30.0), (rig.Finished, Math.Round(rig.Engine.Position, 1)));
        rig.Pass(61);
        Assert.False(rig.Native.OutputInfo.Running);
        rig.Engine.Load(A, autoplay: true, startAt: 5);
        Assert.True(rig.Native.OutputInfo.Running);
    });

    [Fact]
    public void ASongLoadedPausedDoesNotStartTheOutput() => CaptureRig.Run(async rig =>
    {
        await Keep(rig, A);
        rig.Engine.Load(A, autoplay: false, startAt: 2);
        await rig.SettleAsync();
        Assert.DoesNotContain("start output", rig.Native.Calls);
        Assert.Equal((2.0, "Paused"), (rig.Engine.Position, StatesOf(rig)[^1]));
        Assert.Equal(0, rig.Clock.Asleep);
    });

    [Fact]
    public void NothingTicksWhilePaused() => CaptureRig.Run(async rig =>
    {
        await Keep(rig, A);
        rig.Engine.Load(A, autoplay: true, startAt: 0);
        rig.Pass(3);
        await rig.SettleAsync();
        Assert.Equal(1, rig.Clock.Asleep);
        rig.Engine.Pause();
        rig.Pass(61);
        var read = rig.Native.EventsReadAt;
        Assert.Equal((0, false), (rig.Clock.Asleep, rig.Tab.IsBusy));
        await Task.Run(() => Thread.Sleep(100));
        Assert.Equal(read, rig.Native.EventsReadAt);
    });

    [Fact]
    public void DisposingEndsTheEventsThread() => CaptureRig.Run(async rig =>
    {
        await Keep(rig, A);
        rig.Engine.Load(A, autoplay: true, startAt: 0);
        await rig.SettleAsync();
        rig.States.Clear();
        var poller = rig.Native.Poller!;
        rig.Engine.Dispose();
        Assert.False(rig.Native.OutputInfo.Running);
        rig.Native.Say(new PipelineEvent.Ended(1));
        Assert.True(await Task.Run(() => poller.Join(5000)));
        rig.Asked();
        Assert.Equal((0, 0), (rig.States.Count, rig.Finished));
    });

    [Fact]
    public void AnOutputThatIsLostOrLateIsAskedForAgain() => CaptureRig.Run(async rig =>
    {
        await Keep(rig, A);
        rig.Native.RefusesOutput = true;
        rig.Engine.Load(A, autoplay: true, startAt: 0);
        rig.Pass(2);
        rig.Native.RefusesOutput = false;
        rig.Pass(1);
        Assert.True(rig.Native.OutputInfo.Running);
        rig.Native.OutputInfo = rig.Native.OutputInfo with { Running = false };
        rig.Pass(1);
        Assert.True(rig.Native.OutputInfo.Running);
    });

    [Fact]
    public void AnotherOutputIsToldOnceAndItsNameIsNotLogged() => CaptureRig.Run(async rig =>
    {
        await Keep(rig, A);
        var outputs = new List<(string?, bool)>();
        rig.Engine.OnOutputChange = output => outputs.Add((output.DeviceName, output.IsOwnSpeaker));
        rig.Engine.Load(A, autoplay: true, startAt: 0);
        rig.Pass(3);
        rig.Native.OutputInfo = rig.Native.OutputInfo with { DeviceName = "Somebody's Earphones", Reopens = 1 };
        rig.Pass(3);
        Assert.Equal([("Speakers", false), ("Somebody's Earphones", false)], outputs);
        Assert.DoesNotContain(rig.Trace, line => line.Contains("Somebody"));
        rig.Native.OutputInfo = rig.Native.OutputInfo with { HasDevice = false };
        Assert.Null(rig.Engine.OutputDescription);
    });

    [Fact]
    public void LouderSongsAreTurnedDownOnlyWhenAsked() => CaptureRig.Run(rig =>
    {
        rig.Engine.Load(A, autoplay: true, startAt: 0);
        rig.Asked();
        rig.Tab.Player(rig.Tab.Token(1), A.VideoId, 30, loudness: 6);
        var item = rig.Native.Now!.Value.Item;
        Assert.Equal(1, rig.Native.Gains[item]);
        rig.Engine.IsLoudnessNormalizationEnabled = true;
        Assert.Equal(0.501, rig.Native.Gains[item], 3);
        rig.Tab.Player(rig.Tab.Token(1), A.VideoId, 30, loudness: -6);
        Assert.Equal(1, rig.Native.Gains[item]);
    });

    [Fact]
    public void TheSoundTheVolumeAndTheSeparationReachTheEngine() => CaptureRig.Run(rig =>
    {
        rig.Engine.Volume = 0.5;
        Assert.Equal(0.5f, rig.Native.Level);
        rig.Engine.RunLevel = 0;
        rig.Engine.Volume = 0.8;
        Assert.Equal((0f, 0.8), (rig.Native.Level, rig.Engine.Volume));
        rig.Engine.SetSeparation(0.6f);
        Assert.Equal((0.6f, 14f), rig.Native.Separation);
        var profile = new SoundProfile
        {
            IsFullSound = true, Mode = EqualizerMode.Parametric, Points = [new EqualizerPoint(1, PointKind.Notch, true, 440, 0, 3)],
        };
        rig.Engine.Apply(profile);
        Assert.Same(profile, rig.Native.Sound);
    });

    [Fact]
    public void AMeteredConnectionHoldsDownloadsAndFetchingAhead() => CaptureRig.Run(rig =>
    {
        var told = 0;
        rig.Engine.OnDownloadHoldChange = () => told++;
        rig.Network.Turn(isMetered: true);
        rig.Engine.StartDownloads([A.VideoId]);
        rig.Engine.FetchAhead([B]);
        Assert.Empty(rig.Asked().Where(line => line != "held false"));
        Assert.Equal((true, 1, 0), (rig.Engine.IsWaitingForUnmetered, told, rig.Clock.Asleep));
        rig.Engine.IsMeteredAllowed = true;
        Assert.Contains($"load T1 {A.VideoId}", rig.Asked());
        Assert.Equal((false, 2), (rig.Engine.IsWaitingForUnmetered, told));
    });

    /// <summary>A hundred of them would otherwise be tried and marked as failed, one after the other.</summary>
    [Fact]
    public void WithoutANetworkDownloadsWait() => CaptureRig.Run(rig =>
    {
        _ = rig.Engine;
        rig.Network.Turn(isOnline: false);
        rig.Tab.Turn(new TabPhase.Failed("No connection."));
        rig.Engine.StartDownloads([A.VideoId, B.VideoId]);
        rig.Pass(5);
        Assert.Equal((0, false, 0), (rig.Downloads.Count, rig.Engine.IsWaitingForUnmetered, rig.Clock.Asleep));
        rig.Tab.Turn(new TabPhase.Loaded(true, rig.Clock.Now()));
        rig.Asked();
        rig.Network.Turn();
        Assert.Contains($"load T1 {A.VideoId}", rig.Asked());
    });
}
