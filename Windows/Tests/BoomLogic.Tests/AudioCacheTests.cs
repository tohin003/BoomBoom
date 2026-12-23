using BoomBoom.Logic;
using Xunit;

namespace BoomBoom.Logic.Tests;

public class AudioCacheTests
{
    private static async Task Store(CaptureRig rig, string videoId, int seconds = 30)
    {
        var track = (FakeTrack)rig.Native.CreateTrack();
        track.Describe(AudioCodec.Opus, seconds);
        track.Add(0, FakeStream.PacketsIn(seconds));
        track.Seal();
        await rig.Cache.StoreAsync(new CapturedTrack(videoId, track), new CachedTrackDetails(-3.5, new AudioOffer(251, "audio/webm; codecs=\"opus\"", 141_000), rig.Clock.Now()));
    }

    private static CachedTrackDetails? Play(CaptureRig rig, string videoId)
    {
        var kept = rig.Cache.Load(videoId);
        kept?.Track.Dispose();
        return kept?.Details;
    }

    [Fact]
    public void ASongComesBackWithWhatWasKnownOfIt() => CaptureRig.Run(async rig =>
    {
        await Store(rig, "a");
        var details = Play(rig, "a");
        Assert.Equal((-3.5, 141_000, "Opus"), (details!.LoudnessDb, details.Format!.Bitrate, details.Format.CodecName));
        Assert.Equal(1, await rig.Cache.SongCountAsync());
        // Without its details it plays all the same.
        File.WriteAllText(Path.Combine(rig.CacheFolder, "a.json"), "{\"loudnessDb\":");
        Assert.Null(Play(rig, "a"));
        Assert.True(rig.Cache.Contains("a"));
        await rig.Cache.ClearAsync();
        Assert.Equal((0L, 0), (await rig.Cache.UsedBytesAsync(), Directory.GetFiles(rig.CacheFolder).Length));
    });

    [Fact]
    public void TheSongsPlayedLongestAgoGoFirst() => CaptureRig.Run(async rig =>
    {
        foreach (var id in new[] { "a", "b", "c" })
        {
            await Store(rig, id);
            rig.Clock.Jump(60);
        }
        var each = await rig.Cache.UsedBytesAsync() / 3;
        Play(rig, "a");
        rig.Clock.Jump(60);
        rig.Cache.LimitBytes = each * 3;
        await Store(rig, "d");
        Assert.Equal((true, false, true, true),
            (rig.Cache.Contains("a"), rig.Cache.Contains("b"), rig.Cache.Contains("c"), rig.Cache.Contains("d")));
        Assert.False(File.Exists(Path.Combine(rig.CacheFolder, "b.json")));
        rig.Cache.LimitBytes = each;
        Assert.Equal(1, await rig.Cache.SongCountAsync());
        Assert.True(rig.Cache.Contains("d"));
    });

    [Fact]
    public void ADamagedFileIsDeleted() => CaptureRig.Run(async rig =>
    {
        await Store(rig, "a");
        File.WriteAllText(Path.Combine(rig.CacheFolder, "a.boomtrk"), "BOOM");
        Assert.Null(rig.Cache.Load("a"));
        Assert.Empty(Directory.GetFiles(rig.CacheFolder));
    });

    [Fact]
    public void AnIdNeverLeavesTheFolder() => CaptureRig.Run(async rig =>
    {
        await Store(rig, "../../x:y");
        Assert.Equal(["xy.boomtrk", "xy.json"], Directory.GetFiles(rig.CacheFolder).Select(Path.GetFileName).Order());
    });
}
