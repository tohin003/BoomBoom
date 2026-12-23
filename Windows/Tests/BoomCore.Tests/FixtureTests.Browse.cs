using Xunit;
using static BoomBoom.Core.Tests.Recorded;

namespace BoomBoom.Core.Tests;

public class BrowseFixtureTests
{
    [Fact]
    public void Home()
    {
        var page = Parse.BrowsePageOf(Fixture("home"));
        Assert.Equal(
            ["Podcasts", "Romance", "Relax", "Feel good", "Energize", "Commute", "Party", "Workout", "Sad", "Focus", "Sleep"],
            page.Chips.Select(c => c.Title));
        Assert.All(page.Chips, c =>
        {
            Assert.Equal("FEmusic_home", c.Endpoint?.BrowseId);
            Assert.NotNull(c.Endpoint?.Params);
        });
        Assert.NotNull(page.Continuation);
        Assert.Equal(2, page.Shelves.Count);
        var shelf = page.Shelves[0];
        Assert.Equal("India’s biggest hits", shelf.Title);
        Assert.Equal("MUSIC THAT'S HOT AND HAPPENING!", shelf.Strapline);
        Assert.Equal(ShelfLayout.Carousel, shelf.Layout);
        Assert.Equal(10, shelf.Items.Count);
        var playlist = shelf.Items[0].AsPlaylist!;
        Assert.Equal("RDCLAK5uy_kCicKSTh7ylcZSwvrN0vV4dI3eqEpXR4A", playlist.Id);
        Assert.Equal("Hits of 2026 (So Far)", playlist.Title);
        Assert.True(playlist.Artwork.Thumbnails.Count >= 2);
    }

    [Fact]
    public void HomeContinuationHasQuickPicksColumns()
    {
        var page = Parse.BrowseContinuation(Fixture("home_cont"))!;
        Assert.NotNull(page.Continuation);
        var quickPicks = page.Shelves[0];
        Assert.Equal("Quick picks", quickPicks.Title);
        Assert.Equal(ShelfLayout.Columns, quickPicks.Layout);
        Assert.Equal(20, quickPicks.Items.Count);
        var song = quickPicks.Items[0].AsSong!;
        Assert.Equal("Choosin' Texas", song.Title);
        Assert.Equal("MPREb_QC0L98k1tGe", song.Album?.Id);
        Assert.Equal(LikeStatus.Indifferent, song.LikeStatus);
        // Signed out, "Save to library" opens a sign-in prompt, but the remove token is there.
        Assert.Null(song.LibraryTokens?.Add);
        Assert.NotNull(song.LibraryTokens?.Remove);
        Assert.False(song.LibraryTokens!.IsInLibrary);
        Assert.Contains(page.Shelves,
            s => s.Title == "Featured playlists for you" && s.More?.BrowseId == "FEmusic_moods_and_genres");
    }

    [Fact]
    public void Explore()
    {
        var page = Parse.BrowsePageOf(Fixture("explore"));
        Assert.Equal(["New releases", "Charts", "Moods & genres", "Podcasts"], page.Chips.Take(4).Select(c => c.Title));
        Assert.Equal("FEmusic_new_releases", page.Chips[0].Endpoint?.BrowseId);
        Assert.Equal("FEmusic_charts", page.Chips[1].Endpoint?.BrowseId);
        var chill = page.Chips.First(c => c.Title == "Chill");
        Assert.Equal(0xA4C5FF, chill.ColorHex);
        Assert.Equal("FEmusic_moods_and_genres_category", chill.Endpoint?.BrowseId);

        Assert.Equal(["New albums & singles", "Popular episodes", "Trending", "New music videos"],
            page.Shelves.Select(s => s.Title));
        var releases = page.Shelves[0];
        Assert.Equal("FEmusic_new_releases_albums", releases.More?.BrowseId);
        Assert.Equal(24, releases.Items.Count);
        Assert.All(releases.Items, item => Assert.NotNull(item.AsAlbum));
        var episode = page.Shelves[1].Items[0].AsSong!;
        Assert.Equal(SongKind.Episode, episode.Kind);
        Assert.Equal(6000.0, episode.Duration);
        Assert.Equal(["Club Shay Shay"], episode.Artists.Select(a => a.Name));
        Assert.Equal(ShelfLayout.Ranked, page.Shelves[2].Layout);
        Assert.All(page.Shelves[3].Items, item => Assert.Equal(SongKind.Video, item.AsSong?.Kind));
    }

    [Fact]
    public void Charts()
    {
        var page = Parse.BrowsePageOf(Fixture("charts"));
        Assert.Equal("Charts", page.Title);
        Assert.Equal(["Video charts", "Genres", "Top artists", "Weekly top podcast shows"], page.Shelves.Select(s => s.Title));
        var artists = page.Shelves[2];
        Assert.Equal(ShelfLayout.Ranked, artists.Layout);
        Assert.Equal(40, artists.Items.Count);
        var first = artists.Items[0].AsArtist!;
        Assert.Equal("UCR28YDxjDE3ogQROaNdnRbQ", first.Id);
        Assert.Equal("YoungBoy Never Broke Again", first.Name);
        Assert.Equal("15.8M subscribers", first.DetailText);
        Assert.Equal("PL4fGSI1pDJn4yCNzulPkUbxgr4pl0gmI-", page.Shelves[0].Items[0].AsPlaylist!.Id);
    }

    [Fact]
    public void MoodsAndGenres()
    {
        var groups = Parse.ChipGroups(Fixture("moods"));
        Assert.Equal(["Moods & moments", "Genres"], groups.Select(g => g.Title));
        Assert.Equal([12, 38], groups.Select(g => g.Chips.Count));
        var chill = groups[0].Chips[0];
        Assert.Equal("Chill", chill.Title);
        Assert.Equal(new BrowseEndpoint("FEmusic_moods_and_genres_category", "ggMPOg1uX1JOQWZFeDByc2Jm"), chill.Endpoint);
        Assert.Equal(0xA4C5FF, chill.ColorHex);
    }

    [Fact]
    public void Related()
    {
        var shelves = Parse.Shelves(Parse.SectionList(Fixture("related")).Contents);
        Assert.Equal(
            ["You might also like", "Recommended playlists", "Other performances", "Similar artists", "Oasis",
                "About the artist"],
            shelves.Select(s => s.Title));
        Assert.Equal(
            [ShelfLayout.Columns, ShelfLayout.Carousel, ShelfLayout.Columns, ShelfLayout.Carousel, ShelfLayout.Carousel,
                ShelfLayout.Text],
            shelves.Select(s => s.Layout));
        Assert.Equal("MORE FROM", shelves[4].Strapline);
        Assert.Equal("UCmMUZbaYdNH0bEd1PAlAqsA", shelves[4].More?.BrowseId);
        Assert.Contains(shelves[2].Items, item => item.AsSong?.IsExplicit == true);
        Assert.StartsWith("Placeholder artist description", shelves[5].Text);
    }
}
