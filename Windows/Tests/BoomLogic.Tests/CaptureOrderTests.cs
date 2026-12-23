using BoomBoom.Logic;
using Xunit;

namespace BoomBoom.Logic.Tests;

/// <summary>What the broker fetches first, read from what it asks of the page.</summary>
public class CaptureOrderTests
{
    private const string Song = "sssssssssss", Next = "uuuuuuuuuuu", Later = "lllllllllll", Kept = "kkkkkkkkkkk";

    private static void Arrive(FakeCaptureTab tab, int job, string videoId, int seconds, double from = 0, double? to = null)
    {
        var token = tab.Token(job);
        var first = FakeStream.PacketsIn(from);
        tab.Player(token, videoId, seconds);
        tab.Buffer(token, job);
        tab.Append(token, job, [.. FakeStream.Header(seconds), .. FakeStream.Fragment(first, FakeStream.PacketsIn(to ?? seconds) - first)]);
    }

    [Fact]
    public void PlayingThenNextThenLaterThenDownloads() => CaptureRig.Run(rig =>
    {
        rig.Broker.StartDownloads([Kept]);
        Assert.Equal(["held true", $"load T1 {Kept}"], rig.Asked());
        rig.Broker.Track(Song, StreamBroker.Purpose.Playing);
        Assert.Equal(["held true", "cancel T1", $"load T2 {Song}"], rig.Asked());
        rig.Broker.Track(Next, StreamBroker.Purpose.Upcoming);
        rig.Broker.Track(Later, StreamBroker.Purpose.Later);
        Assert.Empty(rig.Asked());
        Arrive(rig.Tab, 2, Song, 30);
        rig.Pass(0.25);
        Assert.Equal(["held true", "cancel T2", $"load T3 {Next}"], rig.Asked());
        Arrive(rig.Tab, 3, Next, 30);
        rig.Pass(0.25);
        Assert.Equal(["held true", "cancel T3", $"load T4 {Later}"], rig.Asked());
        Arrive(rig.Tab, 4, Later, 30);
        rig.Pass(0.25);
        Assert.Equal(["held true", "cancel T4", $"load T5 {Kept}"], rig.Asked());
    });

    [Fact]
    public void AfterAJumpTheListenersPlaceComesFirstThenTheNextSongThenWhatWasSkipped() => CaptureRig.Run(rig =>
    {
        rig.Broker.Track(Song, StreamBroker.Purpose.Playing);
        rig.Broker.Track(Next, StreamBroker.Purpose.Upcoming);
        rig.Asked();
        Arrive(rig.Tab, 1, Song, 200, to: 10);
        rig.Broker.SetPlayhead(150, Song);
        // The page's playhead goes to the listener's place at once, not after a lull.
        Assert.Equal(["pump T1 149.595"], rig.Asked());
        rig.Tab.Append(rig.Tab.Token(1), 1, FakeStream.Fragment(FakeStream.PacketsIn(149), FakeStream.PacketsIn(200) - FakeStream.PacketsIn(149)));
        rig.Pass(0.25);
        Assert.Equal(["held true", "cancel T1", $"load T2 {Next}"], rig.Asked());
        Arrive(rig.Tab, 2, Next, 30);
        rig.Pass(0.25);
        // The part between 10 s and 149 s, last.
        Assert.Equal(["held true", "cancel T2", $"load T3 {Song}"], rig.Asked());
    });

    [Fact]
    public void AJumpBackIntoAMissingPartTakesThePageFromTheNextSong() => CaptureRig.Run(rig =>
    {
        rig.Broker.Track(Song, StreamBroker.Purpose.Playing);
        rig.Broker.SetPlayhead(100, Song);
        rig.Asked();
        Arrive(rig.Tab, 1, Song, 200, from: 99);
        rig.Broker.Track(Next, StreamBroker.Purpose.Upcoming);
        Assert.Equal(["held true", "cancel T1", $"load T2 {Next}"], rig.Asked());
        rig.Broker.SetPlayhead(20, Song);
        Assert.Equal(["held true", "cancel T2", $"load T3 {Song}"], rig.Asked());
        Assert.Equal(FakeStream.PacketsIn(200) - FakeStream.PacketsIn(99), rig.Broker.Track(Song, StreamBroker.Purpose.Playing).Track.HeldPackets);
    });

    /// <summary>The page's player fetches only so far ahead of its own playhead: when it stops short, it is moved on.</summary>
    [Fact]
    public void AFetchThatStopsShortIsMovedOn() => CaptureRig.Run(rig =>
    {
        rig.Broker.Track(Song, StreamBroker.Purpose.Playing);
        rig.Asked();
        Arrive(rig.Tab, 1, Song, 200, to: 10);
        rig.Pass(1.25);
        Assert.Equal(["pump T1 9.605"], rig.Asked());
        rig.Tab.Append(rig.Tab.Token(1), 1, FakeStream.Fragment(FakeStream.PacketsIn(10), FakeStream.PacketsIn(10)));
        rig.Pass(1.25);
        Assert.Equal(["pump T1 19.611"], rig.Asked());
    });

    /// <summary>A song that is no longer wanted cannot be touched by what the page still sends for it.</summary>
    [Fact]
    public void LateAnswersForAnotherSongAreIgnored() => CaptureRig.Run(rig =>
    {
        var first = rig.Broker.Track(Song, StreamBroker.Purpose.Playing);
        rig.Asked();
        var second = rig.Broker.Track(Next, StreamBroker.Purpose.Playing);
        rig.Asked();
        Arrive(rig.Tab, 1, Song, 30);
        rig.Tab.Player(rig.Tab.Token(1), Song, 30, status: "UNPLAYABLE");
        Assert.Equal((0, 0), (first.Track.HeldPackets, second.Track.HeldPackets));
        Assert.Null(first.Failure ?? second.Failure);
        Arrive(rig.Tab, 2, Next, 30);
        Assert.Equal(FakeStream.PacketsIn(30), second.Track.HeldPackets);
    });

    /// <summary>"No player here" about the song before must not open a page over the song after it.</summary>
    [Fact]
    public void ALateRefusalOfAnEarlierLoadOpensNoPage() => CaptureRig.Run(rig =>
    {
        var answer = new TaskCompletionSource<string?>();
        rig.Tab.LoadAnswer = answer.Task;
        rig.Broker.Track(Song, StreamBroker.Purpose.Playing);
        rig.Asked();
        rig.Tab.LoadAnswer = null;
        rig.Broker.Track(Next, StreamBroker.Purpose.Playing);
        rig.Asked();
        answer.SetResult(null);
        Assert.Empty(rig.Asked());
    });

    [Fact]
    public void ARefusedLoadOpensTheSongsPage() => CaptureRig.Run(rig =>
    {
        rig.Tab.LoadAnswer = Task.FromResult<string?>("\"no player\"");
        rig.Broker.Track(Song, StreamBroker.Purpose.Playing);
        Assert.Equal(["held true", $"load T1 {Song}", $"open https://music.youtube.com/watch?v={Song}"], rig.Asked());
    });

    [Fact]
    public void AHundredDownloadsWaitWhileASongPlays() => CaptureRig.Run(async rig =>
    {
        string[] ids = [.. Enumerable.Range(0, 100).Select(i => $"download{i:D3}")];
        rig.Broker.Track(Song, StreamBroker.Purpose.Playing);
        rig.Broker.StartDownloads(ids);
        // Asked for twice, kept once.
        rig.Broker.StartDownloads(ids);
        Assert.Equal(["held true", $"load T1 {Song}"], rig.Asked());
        Arrive(rig.Tab, 1, Song, 200, to: 10);
        rig.Pass(5);
        Assert.DoesNotContain(rig.Asked(), line => line.StartsWith("load", StringComparison.Ordinal));
        rig.ServeSongs();
        rig.Tab.Append(rig.Tab.Token(1), 1, FakeStream.Fragment(FakeStream.PacketsIn(10), FakeStream.PacketsIn(190)));
        rig.Pass(20);
        await rig.SettleAsync();
        Assert.InRange(rig.Downloads.OfType<DownloadEvent.Finished>().Count(), 5, 20);
        // Another song in between does not wait for them.
        rig.Asked();
        rig.Broker.Track(Next, StreamBroker.Purpose.Playing);
        Assert.Contains($"{Next}", rig.Asked().First(line => line.StartsWith("load", StringComparison.Ordinal)));
        for (var i = 0; i < 20; i++)
        {
            rig.Pass(20);
            await rig.SettleAsync();
        }
        Assert.Equal(ids, rig.Downloads.OfType<DownloadEvent.Finished>().Select(done => done.VideoId));
        Assert.Empty(rig.Downloads.OfType<DownloadEvent.Failed>());
        Assert.All(ids, id => Assert.True(rig.Library.Contains(id)));
        // Then everything rests: the page, and the clock.
        Assert.Equal((false, 0), (rig.Tab.IsBusy, rig.Clock.Asleep));
        // The memory does not grow with the list.
        Assert.InRange(rig.Native.OpenTracks, 1, 10);
    });
}
