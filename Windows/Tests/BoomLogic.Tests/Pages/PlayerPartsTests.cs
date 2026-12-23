using BoomBoom.Core;
using BoomBoom.Logic.Pages;
using Xunit;

namespace BoomBoom.Logic.Tests.Pages;

public class PlayerPartsTests
{
    private static QueueEntry Entry(string id) => new(new Song(id, id));

    [Theory]
    [InlineData(760, true, true, true, true, true)]
    [InlineData(620, false, true, true, true, true)]
    [InlineData(500, false, false, true, true, true)]
    [InlineData(450, false, false, false, true, true)]
    [InlineData(360, false, false, false, false, true)]
    [InlineData(300, false, false, false, false, false)]
    public void TheBarGivesWayInTheMacsOrder(double width, bool equalizer, bool modes, bool like, bool position, bool lyrics) =>
        Assert.Equal(new PlayerBarFit(equalizer, modes, like, position, lyrics), PlayerBarFit.Of(width));

    [Fact]
    public void NowPlayingHasASideOnlyWhereThereIsRoomAndASong()
    {
        Assert.Equal(new NowPlayingColumns(true, 460), NowPlayingColumns.Of(1400, 900, true));
        Assert.False(NowPlayingColumns.Of(1400, 900, false).ShowsSide);
        Assert.False(NowPlayingColumns.Of(880, 600, true).ShowsSide);
        Assert.Equal(350, NowPlayingColumns.Of(1000, 600, true).Column);
        Assert.Equal(160, NowPlayingColumns.Of(200, 300, false).Column);
    }

    [Fact]
    public void TheLineThatHasStartedIsLit()
    {
        Lyrics.Line[] lines = [new("a", 1), new("b", 5), new("no time"), new("c", 9)];
        Assert.Null(LyricsLines.At(lines, 0));
        Assert.Equal(0, LyricsLines.At(lines, 0.9));
        Assert.Equal(1, LyricsLines.At(lines, 8));
        Assert.Equal(3, LyricsLines.At(lines, 100));
        Assert.Null(LyricsLines.At([], 3));
    }

    [Fact]
    public void AHandScrollStopsTheFollowingForAFewSeconds()
    {
        Assert.True(new LyricsFollow.Following().Allows(0));
        Assert.False(new LyricsFollow.Resting(1000).Allows(3500));
        Assert.True(new LyricsFollow.Resting(1000).Allows(4001));
    }

    [Fact]
    public void ThePositionLineStaysWhereItWasLetGoUntilTheClockIsThere()
    {
        var (song, other) = (Guid.NewGuid(), Guid.NewGuid());
        var held = new Scrub.Dragging(song, 30);
        Assert.Equal((held, 30), held.Look(song, 2, 0));
        var landing = new Scrub.Landing(song, 30, 1000);
        Assert.Equal((landing, 30), landing.Look(song, 2, 1100));
        Assert.Equal(new Scrub.Idle(), landing.Look(song, 29.5, 1200).Next);
        Assert.Equal(2, landing.Look(song, 2, 2600).Seconds);
        // Another song: a held position says nothing about it.
        Assert.Equal((new Scrub.Idle(), 0), held.Look(other, 0, 0));
    }

    [Fact]
    public void QueueMovesAreCountedBeforeTheMove()
    {
        Assert.Equal((1, 4), PlayerQueueMoves.Dragged(1, 3));
        Assert.Equal((3, 1), PlayerQueueMoves.Dragged(3, 1));
        Assert.Null(PlayerQueueMoves.Dragged(2, 2));
        Assert.Null(PlayerQueueMoves.Keyed(0, -1, 3));
        Assert.Null(PlayerQueueMoves.Keyed(2, 1, 3));
        Assert.Equal((1, 3), PlayerQueueMoves.Keyed(1, 1, 3));
        Assert.Equal((4, 2), PlayerQueueMoves.Next(4, 1));
        Assert.Null(PlayerQueueMoves.Next(2, 1));
        Assert.Null(PlayerQueueMoves.Next(1, 1));
    }

    [Fact]
    public void AListIsPatchedToTheQueue()
    {
        QueueEntry[] all = [.. Enumerable.Range(0, 200).Select(i => Entry($"s{i}"))];
        List<QueueEntry> shown = [.. all[..5]];
        foreach (var queue in new QueueEntry[][]
        {
            [all[0], all[2], all[1], all[3], all[4]],
            [all[0], all[3], all[4]],
            [all[0], all[3], all[7], all[4], all[8]],
            [all[0], all[3] with { Song = new Song("s3", "changed") }, all[7], all[4], all[8]],
            [],
        })
        {
            Assert.True(PlayerQueueMoves.TryPatch(shown, queue));
            Assert.Equal(queue, shown);
        }
        Assert.False(PlayerQueueMoves.TryPatch(shown, all));
        Assert.Empty(shown);
    }

    [Fact]
    public void TheWordsAreTheMacs()
    {
        var song = Entry("s");
        var player = new PlayerState { Queue = [song], CurrentEntryId = song.Id };
        Assert.Equal("Not playing", PlayerWords.PlayingFrom(new PlayerState()));
        Assert.Equal("Playing from your queue", PlayerWords.PlayingFrom(player));
        Assert.Equal("Playing from Velour radio",
            PlayerWords.PlayingFrom(player with { Source = new(QueueSourceKind.Radio, "Radio", "Velour") }));
        Assert.Equal("5:00", PlayerWords.SleepLeft(new SleepTimer.At(301_000), 1000));
        Assert.Equal("End", PlayerWords.SleepLeft(new SleepTimer.EndOfSong(), 0));
        Assert.Equal("", PlayerWords.SleepLeft(null, 0));
        Assert.Equal(0.4, PlayerWords.Stepped(0.3, 1), 6);
        Assert.Equal(0.2, PlayerWords.Stepped(0.3, -1), 6);
        Assert.Equal(1, PlayerWords.Stepped(1, 1), 6);
    }

    [Fact]
    public void NowPlayingShowsTheLyricsWhenThereAreSome()
    {
        var some = new Lyrics([new Lyrics.Line("a")]);
        Assert.Equal(SidePanel.Related, NowPlayingSide.Unpicked(new LoadState<Lyrics?>.Loading(), SidePanel.Related));
        Assert.Equal(SidePanel.Lyrics, NowPlayingSide.Unpicked(new LoadState<Lyrics?>.Loaded(some), SidePanel.UpNext));
        Assert.Equal(SidePanel.UpNext, NowPlayingSide.Unpicked(new LoadState<Lyrics?>.Loaded(null), SidePanel.Lyrics));
        Assert.Equal(SidePanel.UpNext, NowPlayingSide.Unpicked(new LoadState<Lyrics?>.Failed("x"), SidePanel.Lyrics));
    }

    [Fact]
    public void LyricsAreAskedForOnceAndBelongToTheirSong()
    {
        var loop = new TestLoop();
        loop.Run(async () =>
        {
            var requests = 0;
            var api = new PreviewMusicApi(loop, delays: false,
                failOverride: (name, _) => { if (name == "lyrics") requests++; return false; });
            var services = AppServices.Preview(api, time: loop);
            var extras = PlayerExtras.For(services.Player);
            Assert.Same(extras, PlayerExtras.For(services.Player));
            await extras.LoadLyricsAsync();
            Assert.Null(extras.Lyrics.Value.VideoId);

            foreach (var song in api.Catalog.Songs(0, 2))
            {
                services.Player.Play(song);
                await extras.LoadLyricsAsync();
                await extras.LoadLyricsAsync();
                Assert.Equal(song.VideoId, extras.Lyrics.Value.VideoId);
                Assert.True(extras.Lyrics.Value.Load.IsLoaded);
            }
            Assert.Equal(2, requests);
        });
    }
}
