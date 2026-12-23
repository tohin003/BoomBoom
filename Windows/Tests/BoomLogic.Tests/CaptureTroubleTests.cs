using BoomBoom.Logic;
using Xunit;

namespace BoomBoom.Logic.Tests;

/// <summary>What goes wrong around a fetch: the network, the page, the account, the disk and the files.</summary>
public class CaptureTroubleTests
{
    private const string Song = "mmmmmmmmmmm", Other = "ooooooooooo";

    [Fact]
    public void WithoutANetworkASongFailsWithTheTabsMessageAndCanBeTriedAgain() => CaptureRig.Run(rig =>
    {
        rig.Network.Turn(isOnline: false);
        rig.Tab.Phase = new TabPhase.Failed("No connection.");
        var song = rig.Broker.Track(Song, StreamBroker.Purpose.Playing);
        Assert.Equal(["held true", "reload"], rig.Asked());
        rig.Tab.Turn(new TabPhase.Loading());
        rig.Tab.Turn(new TabPhase.Failed("No connection."));
        Assert.Equal("No connection.", song.Failure);
        Assert.Equal((false, 0), (rig.Tab.IsBusy, rig.Clock.Asleep));
        // The network is back, and the listener tries again.
        rig.Network.Turn();
        rig.Tab.Turn(new TabPhase.Loaded(true, rig.Clock.Now()));
        rig.Asked();
        Assert.Null(rig.Broker.Track(Song, StreamBroker.Purpose.Playing).Failure);
        Assert.Equal(["held true", $"load T2 {Song}"], rig.Asked());
    });

    [Fact]
    public void ATabReloadedInMidSongCarriesOnWhereItStopped() => CaptureRig.Run(rig =>
    {
        var song = rig.Broker.Track(Song, StreamBroker.Purpose.Playing);
        rig.Asked();
        var token = rig.Tab.Token(1);
        rig.Tab.Player(token, Song, 30);
        rig.Tab.Buffer(token, 1);
        rig.Tab.Append(token, 1, [.. FakeStream.Header(30), .. FakeStream.Fragment(0, 500)]);
        rig.Tab.Turn(new TabPhase.Loading());
        // The old page's last words.
        rig.Tab.Append(token, 1, FakeStream.Fragment(500, 100));
        Assert.Equal(500, song.Track.HeldPackets);
        rig.Tab.Turn(new TabPhase.Loaded(true, rig.Clock.Now()));
        Assert.Equal([$"load T1 {Song}"], rig.Asked());
        rig.Tab.Player(token, Song, 30);
        rig.Tab.Buffer(token, 1);
        rig.Tab.Append(token, 1, [.. FakeStream.Header(30), .. FakeStream.Fragment(500, FakeStream.PacketsIn(30) - 500)]);
        Assert.True(song.Track.IsComplete);
        Assert.Null(song.Failure);
    });

    private static void ChangeAccountInMidSong(CaptureRig rig, string mimeAfter, out CapturedTrack song)
    {
        song = rig.Broker.Track(Song, StreamBroker.Purpose.Playing);
        rig.Tab.Turn(rig.Tab.Phase);
        rig.Asked();
        var token = rig.Tab.Token(1);
        rig.Tab.Player(token, Song, 30, bitrate: 270_000);
        rig.Tab.Buffer(token, 1);
        rig.Tab.Append(token, 1, [.. FakeStream.Header(30), .. FakeStream.Fragment(0, 500)]);
        Assert.Equal(270_000, rig.Storage.GetLong("capture.bestBitrate"));
        rig.Tab.ActiveProfileId = "second";
        rig.Tab.Turn(new TabPhase.Loading());
        Assert.Equal(0, rig.Storage.GetLong("capture.bestBitrate"));
        rig.Tab.Turn(new TabPhase.Loaded(true, rig.Clock.Now()));
        Assert.Equal([$"load T1 {Song}"], rig.Asked());
        rig.Tab.Player(token, Song, 30, bitrate: 130_000);
        rig.Tab.Buffer(token, 1, mimeAfter);
        rig.Tab.Append(token, 1, [.. FakeStream.Header(30), .. FakeStream.Fragment(500, FakeStream.PacketsIn(30) - 500)]);
    }

    [Fact]
    public void AnotherAccountInMidSongFetchesTheRest() => CaptureRig.Run(rig =>
    {
        ChangeAccountInMidSong(rig, "audio/mp4; codecs=\\\"mp4a.40.2\\\"", out var song);
        Assert.True(song.Track.IsComplete);
        Assert.Equal(130_000, rig.Storage.GetLong("capture.bestBitrate"));
    });

    /// <summary>Packets of two formats in one song would be noise.</summary>
    [Fact]
    public void AnotherAccountsOtherFormatIsNotMixedIn() => CaptureRig.Run(rig =>
    {
        ChangeAccountInMidSong(rig, "audio/webm; codecs=\\\"opus\\\"", out var song);
        Assert.Equal((AudioCodec.Aac, 500), (song.Track.Info!.Codec, song.Track.HeldPackets));
        Assert.NotNull(song.Failure);
        Assert.NotSame(song, rig.Broker.Track(Song, StreamBroker.Purpose.Playing));
    });

    [Theory]
    [InlineData("LOGIN_REQUIRED", null, "Sign in to play this song.")]
    [InlineData("UNPLAYABLE", "Not in your country", "This song can't be played: Not in your country")]
    [InlineData("SOMETHING_NEW", null, "This song can't be played right now.")]
    public void ARefusalSaysWhy(string status, string? reason, string expected) => CaptureRig.Run(rig =>
    {
        var song = rig.Broker.Track(Song, StreamBroker.Purpose.Playing);
        rig.Asked();
        rig.Tab.Player(rig.Tab.Token(1), Song, 30, status: status, reason: reason);
        Assert.Equal(expected, song.Failure);
    });

    [Fact]
    public void AFullDiskFailsTheDownloadAndLeavesTheSongPlaying() => CaptureRig.Run(async rig =>
    {
        rig.ServeSongs();
        rig.Native.IsDiskFull = true;
        rig.Broker.StartDownloads([Song]);
        rig.Pass(1);
        await rig.SettleAsync();
        Assert.Equal(new DownloadEvent.Failed(Song, "There is not enough room on this computer."), rig.Downloads[^1]);
        Assert.Empty(Directory.GetFiles(rig.LibraryFolder));
        var heard = rig.Broker.Track(Other, StreamBroker.Purpose.Playing);
        rig.Pass(1);
        await rig.SettleAsync();
        Assert.Equal((true, null), (heard.Track.IsComplete, heard.Failure));
        Assert.Empty(Directory.GetFiles(rig.CacheFolder));
        // There is room again: the retry keeps it, from memory.
        rig.Native.IsDiskFull = false;
        rig.Asked();
        rig.Broker.StartDownloads([Song]);
        rig.Pass(2);
        await rig.SettleAsync();
        Assert.IsType<DownloadEvent.Finished>(rig.Downloads[^1]);
        Assert.DoesNotContain(rig.Asked(), line => line.Contains("load"));
    });

    [Fact]
    public void ADamagedDownloadIsReportedAndFetchedAgain() => CaptureRig.Run(async rig =>
    {
        rig.ServeSongs();
        var file = Path.Combine(rig.LibraryFolder, $"{Song}.boomtrk");
        File.WriteAllText(file, "FAKE 0 9999\ncut off");
        rig.Broker.StartDownloads([Song]);
        Assert.IsType<DownloadEvent.Finished>(Assert.Single(rig.Downloads));
        // Only playing it shows the damage. It is fetched for the listener as any other song.
        var song = rig.Broker.Track(Song, StreamBroker.Purpose.Playing);
        Assert.IsType<DownloadEvent.Failed>(rig.Downloads[^1]);
        Assert.False(rig.Library.Contains(Song));
        Assert.True(File.Exists(file + ".damaged"));
        rig.Pass(1);
        Assert.True(song.Track.IsComplete);
        rig.Broker.StartDownloads([Song]);
        rig.Pass(2);
        await rig.SettleAsync();
        Assert.IsType<DownloadEvent.Finished>(rig.Downloads[^1]);
        Assert.False(File.Exists(file + ".damaged"));
        Assert.NotNull(rig.Library.Load(Song, out _) is { } kept ? Closed(kept) : null);
    });

    private static KeptTrack Closed(KeptTrack kept)
    {
        kept.Track.Dispose();
        return kept;
    }

    [Fact]
    public void ASongRemovedAndAskedForAgainAtOnceIsKept() => CaptureRig.Run(async rig =>
    {
        rig.ServeSongs();
        rig.Broker.StartDownloads([Song]);
        rig.Pass(1);
        await rig.SettleAsync();
        rig.Broker.RemoveDownloads([Song]);
        rig.Broker.StartDownloads([Song]);
        rig.Pass(2);
        await rig.SettleAsync();
        Assert.True(File.Exists(Path.Combine(rig.LibraryFolder, $"{Song}.boomtrk")));
        Assert.Equal(2, rig.Downloads.OfType<DownloadEvent.Finished>().Count());
    });

    /// <summary>A copy fetched under a free account is fetched afresh for a Premium one, but plays without a connection.</summary>
    [Fact]
    public void APoorerCachedCopyIsReplacedOnlyWithAConnection() => CaptureRig.Run(async rig =>
    {
        rig.ServeSongs(bitrate: 130_000);
        rig.Broker.Track(Song, StreamBroker.Purpose.Playing);
        rig.Pass(1);
        await rig.SettleAsync();
        for (var i = 0; i < 12; i++) rig.Broker.Track($"filler{i:D5}", StreamBroker.Purpose.Playing);
        rig.Storage.Set("capture.bestBitrate", 270_000L);
        rig.Network.Turn(isOnline: false);
        Assert.True(rig.Broker.Track(Song, StreamBroker.Purpose.Playing).IsFromCache);
        for (var i = 0; i < 12; i++) rig.Broker.Track($"filler{i:D5}", StreamBroker.Purpose.Playing);
        rig.Network.Turn();
        Assert.False(rig.Broker.Track(Song, StreamBroker.Purpose.Playing).IsFromCache);
    });

    [Fact]
    public void NoAddressReachesTheLog() => CaptureRig.Run(rig =>
    {
        rig.Tab.Post("""{"t":"error","where":"append","message":"failed at https://a.googlevideo.com/videoplayback?sig=SECRET"}""");
        Assert.Equal(["script error in append: (names an address)"], rig.Trace);
    });
}
