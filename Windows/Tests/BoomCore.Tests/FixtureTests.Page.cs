using Xunit;
using static BoomBoom.Core.Tests.Recorded;

namespace BoomBoom.Core.Tests;

public class PageFixtureTests
{
    [Fact]
    public void Album()
    {
        var page = Parse.AlbumPageOf(Fixture("album"), "MPREb_9nqEki4ZDpp")!;
        var album = page.Album;
        Assert.Equal("(What's The Story) Morning Glory? (Remastered)", album.Title);
        Assert.Equal([new ArtistRef("Oasis", "UCmMUZbaYdNH0bEd1PAlAqsA")], album.Artists);
        Assert.Equal("1995", album.Year);
        Assert.Equal("Album", album.TypeText);
        Assert.Equal("OLAK5uy_lGQfnMNGvYCRdDq9ZLzJV2BJL2aHQsz9Y", album.PlaylistId);
        Assert.Equal([60, 120, 226, 544], album.Artwork.Thumbnails.Select(t => t.Width));
        Assert.Equal("40 songs • 2 hours, 49 minutes", page.StatsText);
        Assert.StartsWith("Placeholder album description", page.Description);
        Assert.Equal(40, page.Tracks.Count);
        Assert.All(page.Tracks, t =>
        {
            Assert.NotNull(t.Duration);
            Assert.NotNull(t.SetVideoId);
        });
        var hello = page.Tracks[0];
        Assert.Equal("7HF1Sfos3v4", hello.VideoId);
        Assert.Equal("Hello", hello.Title);
        Assert.Equal(204.0, hello.Duration);
        Assert.Equal("AFA972E043EDE82F", hello.SetVideoId);
        Assert.Equal("14M plays", hello.PlaysText);
        Assert.Equal(album.Artists, hello.Artists);
        Assert.Equal(new AlbumRef(album.Title, "MPREb_9nqEki4ZDpp"), hello.Album);
        Assert.Equal(album.Artwork, hello.Artwork);
        Assert.Equal(["Other versions", "Releases for you"], page.Shelves.Select(s => s.Title));
        Assert.Contains(page.Shelves[1].Items, item => item.AsAlbum?.IsExplicit == true);
    }

    [Fact]
    public void Artist()
    {
        var (page, channelId) = Parse.ArtistPageOf(Fixture("artist"), "UCmMUZbaYdNH0bEd1PAlAqsA")!;
        Assert.Equal("Oasis", page.Artist.Name);
        Assert.Equal("UCmMUZbaYdNH0bEd1PAlAqsA", page.Artist.Id);
        Assert.Equal("UCUDVBtnOQi4c7E8jebpjc9Q", channelId);
        Assert.Equal("4.68M subscribers", page.SubscribersText);
        Assert.Equal("31.6M monthly audience", page.MonthlyListenersText);
        Assert.False(page.IsSubscribed);
        Assert.True(page.Banner.AspectRatio > 2);
        Assert.Equal("RDAOkjHYJjL1a3xspEyVkhHAsg", page.Shuffle?.PlaylistId);
        Assert.Equal(new WatchEndpoint("t0BFye8j43s", "RDEMkjHYJjL1a3xspEyVkhHAsg", "wAEB"), page.Radio);
        Assert.StartsWith("Placeholder artist description", page.Description);
        Assert.Equal(
            ["Top songs", "Albums", "Singles & EPs", "Videos", "Latest episodes", "Podcasts", "Live performances",
                "Featured on", "Playlists by Oasis", "Fans might also like", "About"],
            page.Shelves.Select(s => s.Title));
        var top = page.Shelves[0];
        Assert.Equal(ShelfLayout.List, top.Layout);
        // The link as YouTube Music gives it: the playlist's browse id (`VL…`) with the page's params.
        Assert.Equal(
            new BrowseEndpoint("VLOLAK5uy_kGykcqHKDHRHuJ2sE8EcduYEr1FtafoQs", "ggMCCAI%3D", PageType.Playlist), top.More);
        Assert.Equal(["Wonderwall", "Don't Look Back in Anger"],
            top.Items.Select(i => i.AsSong?.Title).Where(t => t != null).Take(2));
        Assert.Equal("MPADUCmMUZbaYdNH0bEd1PAlAqsA", page.Shelves[1].More?.BrowseId);
        Assert.Equal("EP", page.Shelves[2].Items[1].AsAlbum!.TypeText);
        Assert.All(page.Shelves[3].Items, item => Assert.Equal(SongKind.Video, item.AsSong?.Kind));
        Assert.All(page.Shelves[9].Items, item => Assert.NotNull(item.AsArtist));
        Assert.Equal(ShelfLayout.Text, page.Shelves[^1].Layout);
    }

    [Fact]
    public void Playlist()
    {
        var page = Parse.PlaylistPageOf(Fixture("playlist"), "RDCLAK5uy_kIHyENe_MJL0ztoFsyFrKTZFQMsVmXzWo")!;
        Assert.Equal("RDCLAK5uy_kIHyENe_MJL0ztoFsyFrKTZFQMsVmXzWo", page.Playlist.Id);
        Assert.Equal("Presenting Oasis", page.Playlist.Title);
        Assert.Equal("YouTube Music", page.AuthorName);
        Assert.Equal("51 songs • 4 hours, 5 minutes", page.StatsText);
        Assert.Equal("The most played hits and essential tracks.", page.Description);
        Assert.False(page.IsEditable);
        Assert.Equal(51, page.Tracks.Count);
        Assert.Null(page.Continuation);
        Assert.NotNull(Parse.SectionContinuation(Fixture("playlist")));
        var first = page.Tracks[0];
        Assert.Equal("P7yS26LVcLs", first.VideoId);
        Assert.Equal("Slide Away", first.Title);
        Assert.Equal(383.0, first.Duration);
        Assert.Equal("56B44F6D10557CC6", first.SetVideoId);
        Assert.Equal(["UCmMUZbaYdNH0bEd1PAlAqsA"], first.Artists.Select(a => a.Id));
        Assert.Contains(page.Tracks, t => t.IsExplicit);
    }

    [Fact]
    public void PlaylistTracksScrollOn()
    {
        var page = Parse.PlaylistPageOf(Fixture("playlist_big"), "RDCLAK5uy_mgHrXs_5F6wPwPFA47S8yrzCfjCi4AXDE")!;
        Assert.Equal("All-Time Alt", page.Playlist.Title);
        Assert.Equal("160 songs • 6+ hours", page.StatsText);
        Assert.Equal(40, page.Tracks.Count);
        // The newer token form: a trailing continuationItemRenderer.
        Assert.StartsWith("4qmFsgKNARItVkxSRENMQUs1dXlf", page.Continuation);

        var more = Parse.SongsContinuationOf(Fixture("playlist_tracks_cont"))!;
        Assert.Equal(60, more.Songs.Count);
        Assert.Null(more.Continuation);
        Assert.Equal("Lonely Boy", more.Songs[0].Title);
        Assert.All(more.Songs, s => Assert.NotNull(s.SetVideoId));

        var related = Parse.BrowseContinuation(Fixture("playlist_cont"))!;
        Assert.Equal(["Related playlists"], related.Shelves.Select(s => s.Title));
        Assert.Equal(10, related.Shelves[0].Items.Count);
    }

    [Fact]
    public void RadioQueue()
    {
        var queue = Parse.WatchQueueOf(Fixture("watch_radio"), new WatchEndpoint(VideoId: "rj5wZqReXQE"))!;
        Assert.Equal(50, queue.Songs.Count);
        Assert.Equal(0, queue.CurrentIndex);
        Assert.Equal("RDAMVMrj5wZqReXQE", queue.PlaylistId);
        Assert.Equal("MPLYt_9nqEki4ZDpp-3", queue.LyricsBrowseId);
        Assert.Equal("MPTRt_9nqEki4ZDpp-3", queue.RelatedBrowseId);
        // The legacy radio form: continuations[0].nextRadioContinuationData.
        Assert.StartsWith("CDISPhILd0poV3d0MU9tVDgi", queue.Continuation);
        var first = queue.Songs[0];
        Assert.Equal("rj5wZqReXQE", first.VideoId);
        Assert.Equal(SongKind.Song, first.Kind);
        Assert.Equal(259.0, first.Duration);
        Assert.Equal("MPREb_9nqEki4ZDpp", first.Album?.Id);
        Assert.Equal([new ArtistRef("Oasis", "UCmMUZbaYdNH0bEd1PAlAqsA")], first.Artists);
        Assert.Equal("56B44F6D10557CC6", first.SetVideoId);
        Assert.Equal(6, first.Artwork.Thumbnails.Count);

        var more = Parse.SongsContinuationOf(Fixture("watch_cont"))!;
        Assert.Equal(49, more.Songs.Count);
        Assert.NotNull(more.Continuation);
    }

    [Fact]
    public void PlaylistQueue()
    {
        var queue = Parse.WatchQueueOf(
            Fixture("watch_playlist"), new WatchEndpoint(PlaylistId: "OLAK5uy_lGQfnMNGvYCRdDq9ZLzJV2BJL2aHQsz9Y"))!;
        Assert.Equal(40, queue.Songs.Count);
        Assert.Equal(0, queue.CurrentIndex);
        Assert.Equal("OLAK5uy_lGQfnMNGvYCRdDq9ZLzJV2BJL2aHQsz9Y", queue.PlaylistId);
        Assert.Null(queue.Continuation);
        Assert.Equal("MPLYt_kEaQ8Pm2AvV", queue.LyricsBrowseId);
        Assert.Equal("MPTRt_kEaQ8Pm2AvV", queue.RelatedBrowseId);
        Assert.Equal("Wonderwall", queue.Songs[2].Title);
        Assert.Equal(280.0, queue.Songs[2].Duration);
        // Video bylines read "Oasis • 7.1M views • 49K likes": the views are kept, the likes are not plays.
        Assert.Equal("7.1M views", queue.Songs[0].PlaysText);
        Assert.All(queue.Songs, s => Assert.DoesNotContain("like", s.PlaysText ?? ""));
    }

    /// The lyrics in the test file are placeholder lines (no song's words are kept in the repository); the shape of
    /// the answer is the real one.
    [Fact]
    public void Lyrics()
    {
        var lyrics = Parse.LyricsOf(Fixture("lyrics"))!;
        Assert.Equal("Source: Musixmatch", lyrics.Source);
        Assert.False(lyrics.IsTimed);
        Assert.Equal("Placeholder lyric line 1", lyrics.Lines[0].Text);
        Assert.Equal(50, lyrics.Lines.Count);
        Assert.Equal("", lyrics.Lines[6].Text);
        Assert.Equal("Placeholder lyric line 42", lyrics.Lines[^1].Text);
    }

    [Fact]
    public void TimedLyrics()
    {
        var response = Obj(("contents", Obj(("elementRenderer", Obj(("newElement", Obj(("type", Obj(("componentType",
            Obj(("model", Obj(("timedLyricsModel", Obj(("lyricsData", Obj(
                ("timedLyricsData", Arr(
                    Obj(("lyricLine", "Placeholder timed line 1"), ("cueRange", Obj(("startTimeMilliseconds", "15200")))),
                    Obj(("lyricLine", "Placeholder timed line 2"), ("cueRange", Obj(("startTimeMilliseconds", "19000")))))),
                ("sourceMessage", "Source: LyricFind")))))))))))))))))).El();
        var lyrics = Parse.LyricsOf(response)!;
        Assert.True(lyrics.IsTimed);
        Assert.Equal([15.2, 19.0], lyrics.Lines.Select(l => l.Start));
        Assert.Equal("Source: LyricFind", lyrics.Source);
    }
}
