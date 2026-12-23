using System.Text.Json.Nodes;
using Xunit;
using static BoomBoom.Core.Tests.Recorded;

namespace BoomBoom.Core.Tests;

public class SearchFixtureTests
{
    [Fact]
    public void Suggestions()
    {
        var suggestions = Parse.SearchSuggestions(Fixture("suggestions"));
        var queries = suggestions.OfType<SearchSuggestion.Query>().Select(q => q.Suggestion).ToList();
        var items = suggestions.OfType<SearchSuggestion.Item>().Select(i => i.Music).ToList();
        Assert.Equal(
            ["taylor swift", "taylor swift songs", "taylor swift love story", "taylor swift ophelia",
                "taylor swift lover", "taylor swift playlist"],
            queries.Select(q => q.Text));
        Assert.Equal(
            [new SuggestedQuery.Run("taylor sw", true), new SuggestedQuery.Run("ift", false)],
            queries[0].Runs);
        Assert.All(queries, q => Assert.False(q.IsFromHistory));
        Assert.Equal(5, items.Count);
        var artist = items[0].AsArtist!;
        Assert.Equal("UCPC0L1d253x-KuMNwa05TpA", artist.Id);
        Assert.Equal("Taylor Swift", artist.Name);
        Assert.Equal("408M monthly audience", artist.DetailText);
        var song = items[1].AsSong!;
        Assert.Equal("aZ1hziFhj1o", song.VideoId);
        Assert.Equal("Love Story", song.Title);
        Assert.Equal(SongKind.Song, song.Kind);
        Assert.Equal([new ArtistRef("Taylor Swift", "UCPC0L1d253x-KuMNwa05TpA")], song.Artists);
        Assert.Equal(new AlbumRef("Fearless (Platinum Edition)", "MPREb_u721jSRXVRq"), song.Album);
        Assert.Equal("1.2B plays", song.PlaysText);
        var album = items[3].AsAlbum!;
        Assert.Equal("Lover", album.Title);
        Assert.Equal("2019", album.Year);
        Assert.Equal("Album", album.TypeText);
        // Queries come first, then the items, as YouTube Music lists them.
        Assert.Equal(6, suggestions.ToList().FindIndex(s => s is SearchSuggestion.Item));
    }

    [Fact]
    public void HistorySuggestionIsFlagged()
    {
        var response = Obj(("contents", Arr(Obj(("searchSuggestionsSectionRenderer", Obj(("contents", Arr(
            Obj(("historySuggestionRenderer", Obj(
                ("suggestion", Obj(("runs", Arr(Obj(("text", "oasis")))))),
                ("navigationEndpoint", Obj(("searchEndpoint", Obj(("query", "oasis")))))))),
            Obj(("someNewRenderer", Obj(("whatever", 1)))))))))))).El();
        var suggestions = Parse.SearchSuggestions(response);
        Assert.Equal(
            [new SearchSuggestion.Query(
                new SuggestedQuery("oasis", [new SuggestedQuery.Run("oasis", false)], IsFromHistory: true))],
            suggestions);
    }

    [Fact]
    public void SongsUnderAnArtistCardAreThatArtists()
    {
        static JsonObject Row(string title, string videoId, params JsonNode?[] line) => Obj(
            ("musicResponsiveListItemRenderer", Obj(
                ("flexColumns", Arr(
                    Obj(("musicResponsiveListItemFlexColumnRenderer", Obj(("text", Obj(("runs", Arr(
                        Obj(("text", title), ("navigationEndpoint", Obj(("watchEndpoint", Obj(("videoId", videoId))))))))))))),
                    Obj(("musicResponsiveListItemFlexColumnRenderer", Obj(("text", Obj(("runs", Arr(line))))))))),
                ("playlistItemData", Obj(("videoId", videoId))))));
        static JsonObject ArtistLink(string name, string id) => Obj(
            ("text", name),
            ("navigationEndpoint", Obj(("browseEndpoint", Obj(
                ("browseId", id),
                ("browseEndpointContextSupportedConfigs", Obj(("browseEndpointContextMusicConfig",
                    Obj(("pageType", "MUSIC_PAGE_TYPE_ARTIST"))))))))));
        static JsonObject Text(string text) => Obj(("text", text));
        var card = Obj(
            ("title", Obj(("runs", Arr(ArtistLink("The Example Band", "UCexampleband"))))),
            ("subtitle", Obj(("runs", Arr(Text("Artist"), Text(" \u2022 "), Text("1M monthly audience"))))),
            ("contents", Arr(
                // The service leaves the artist out of these lines: the card says whose they are.
                Row("First Song", "aaaaaaaaaaa", Text("Song"), Text(" \u2022 "), Text("3:05")),
                Row("Second Song", "bbbbbbbbbbb", Text("Song"), Text(" \u2022 "),
                    ArtistLink("Somebody Else", "UCsomebodyelse"), Text(" \u2022 "), Text("4:10"))))).El();
        var shelf = Parse.TopResultShelf(card, 0)!;
        Assert.Equal(3, shelf.Items.Count);
        Assert.Equal("UCexampleband", shelf.Items[0].AsArtist?.Id);
        var first = shelf.Items[1].AsSong!;
        Assert.Equal([new ArtistRef("The Example Band", "UCexampleband")], first.Artists);
        Assert.Equal(185.0, first.Duration);
        var second = shelf.Items[2].AsSong!;
        Assert.Equal([new ArtistRef("Somebody Else", "UCsomebodyelse")], second.Artists);
    }

    [Fact]
    public void UnfilteredSearchFlatLayout()
    {
        var results = Parse.SearchResultsOf(Fixture("search_all"), "oasis wonderwall", null);
        Assert.Null(results.Continuation);
        Assert.Equal(
            ["Top result", "Artists", "Songs", "Videos", "Albums", "Community playlists", "Episodes", "Profiles",
                "Featured playlists", "Podcasts"],
            results.Shelves.Select(s => s.Title));
        var top = results.Shelves[0];
        Assert.Equal(ShelfLayout.TopResult, top.Layout);
        Assert.Equal(4, top.Items.Count);
        var topSong = top.Items[0].AsSong!;
        Assert.Equal("6hzrDeceEKc", topSong.VideoId);
        Assert.Equal("Wonderwall", topSong.Title);
        Assert.Equal(SongKind.Video, topSong.Kind);
        Assert.Equal(280.0, topSong.Duration);
        Assert.Equal("716M views", topSong.PlaysText);
        Assert.Equal([new ArtistRef("Oasis", "UCmMUZbaYdNH0bEd1PAlAqsA")], topSong.Artists);

        var songs = results.Shelves[2];
        Assert.Equal(ShelfLayout.List, songs.Layout);
        Assert.Equal(SearchFilter.Songs, songs.MoreFilter);
        Assert.Equal(5, songs.Items.Count);
        var first = songs.Items[0].AsSong!;
        Assert.Equal("rj5wZqReXQE", first.VideoId);
        Assert.Equal(SongKind.Song, first.Kind);
        Assert.Equal("1.7B plays", first.PlaysText);
        Assert.Equal(["UCmMUZbaYdNH0bEd1PAlAqsA"], first.Artists.Select(a => a.Id));

        var album = results.Shelves[4].Items[0].AsAlbum!;
        Assert.Equal("MPREb_9nqEki4ZDpp", album.Id);
        Assert.Equal("Album", album.TypeText);
        Assert.Equal("1995", album.Year);
        Assert.Equal("OLAK5uy_lGQfnMNGvYCRdDq9ZLzJV2BJL2aHQsz9Y", album.PlaylistId);
        Assert.Equal("Single", results.Shelves[4].Items[1].AsAlbum!.TypeText);

        var episode = results.Shelves[6].Items[0].AsSong!;
        Assert.Equal(SongKind.Episode, episode.Kind);
        Assert.Equal(["100 головних пісень"], episode.Artists.Select(a => a.Name));
        Assert.Equal("@VitalyLvov", results.Shelves[7].Items[0].AsArtist!.DetailText);
        Assert.Equal("RDCLAK5uy_mgHrXs_5F6wPwPFA47S8yrzCfjCi4AXDE", results.Shelves[8].Items[0].AsPlaylist!.Id);
        Assert.Equal("PLEkYVqCNcvxg", results.Shelves[9].Items[0].AsPlaylist!.Id);
    }

    [Fact]
    public void SongsFilteredSearch()
    {
        var results = Parse.SearchResultsOf(Fixture("search_songs"), "oasis wonderwall", SearchFilter.Songs);
        var shelf = Assert.Single(results.Shelves);
        Assert.Equal("Songs", shelf.Title);
        Assert.Equal(20, shelf.Items.Count);
        Assert.All(shelf.Items, item => Assert.Equal(SongKind.Song, item.AsSong?.Kind));
        Assert.All(shelf.Items, item => Assert.NotNull(item.AsSong?.Duration));
        Assert.StartsWith("EqkDEhBvYXNpcyB3b25kZXJ3YWxs", results.Continuation);
        var first = shelf.Items[0].AsSong!;
        Assert.Equal("Wonderwall", first.Title);
        Assert.Equal(259.0, first.Duration);
        Assert.Equal(new AlbumRef("(What's The Story) Morning Glory? (Remastered)", "MPREb_9nqEki4ZDpp"), first.Album);
    }

    [Fact]
    public void SearchContinuation()
    {
        var page = Parse.SearchContinuation(Fixture("search_cont"))!;
        Assert.Equal(20, page.Items.Count);
        Assert.NotNull(page.Continuation);
        Assert.All(page.Items, item => Assert.NotNull(item.AsSong));
    }

    [Fact]
    public void FilterParamsRoundTrip()
    {
        foreach (var filter in Enum.GetValues<SearchFilter>())
        {
            Assert.Equal(filter, Parse.SearchFilterOf(Parse.SearchParams(filter)));
        }
        // The chips of a live answer use other trailing bytes.
        Assert.Equal(SearchFilter.Songs, Parse.SearchFilterOf("EgWKAQIIAWoSEAQQBRADEAkQChAQEBUQDhAR"));
        Assert.Equal(SearchFilter.Artists, Parse.SearchFilterOf("EgWKAQIgAWoSEAQQBRADEAkQChAQEBUQDhAR"));
        Assert.Null(Parse.SearchFilterOf("not base64!"));
    }
}
