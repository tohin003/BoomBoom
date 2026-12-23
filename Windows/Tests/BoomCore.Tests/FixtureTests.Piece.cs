using System.Text.Json;
using System.Text.Json.Nodes;
using Xunit;
using static BoomBoom.Core.Tests.Recorded;

namespace BoomBoom.Core.Tests;

public class ParsePieceTests
{
    [Theory]
    [InlineData("3:45", 225)]
    [InlineData("0:07", 7)]
    [InlineData("1:02:03", 3723)]
    [InlineData("1 hr 40 min", 6000)]
    [InlineData("52 min", 3120)]
    [InlineData("45 sec", 45)]
    public void Durations(string text, double seconds) => Assert.Equal(seconds, Parse.DurationOf(text));

    [Theory]
    [InlineData("")]
    [InlineData(" ")]
    [InlineData("2,343")]
    [InlineData("abc")]
    [InlineData("3:4a")]
    [InlineData("1995")]
    public void NotDurations(string text) => Assert.Null(Parse.DurationOf(text));

    [Fact]
    public void SongLine()
    {
        static JsonElement Run(string text, string? browseId = null) => (browseId == null
            ? Obj(("text", text))
            : Obj(("text", text), ("navigationEndpoint", Obj(("browseEndpoint", Obj(("browseId", browseId))))))).El();
        var runs = new List<JsonElement>
        {
            Run("Song"), Run(" • "),
            Run("Artist A", "UCa"), Run(" & "),
            Run("Artist B"), Run(" • "),
            Run("The Album", "MPREb_x"), Run(" • "),
            Run("3:05"), Run(" • "), Run("2019"), Run(" • "), Run("12M plays"),
        };
        var info = Parse.SongInfoOf(runs, skipTypeSpec: true);
        Assert.Equal("Song", info.TypeText);
        Assert.Equal([new ArtistRef("Artist A", "UCa"), new ArtistRef("Artist B")], info.Artists);
        Assert.Equal(new AlbumRef("The Album", "MPREb_x"), info.Album);
        Assert.Equal(185.0, info.Duration);
        Assert.Equal("2019", info.Year);
        Assert.Equal("12M plays", info.CountText);
        // Without the type word, an unlinked first name stays an artist.
        Assert.Equal(2, Parse.SongInfoOf(runs.Skip(2).ToList(), skipTypeSpec: true).Artists.Count);
        // A filtered result line "Oasis • Album • 3:05" whose artist is not a link keeps the artist.
        var unlinked = new List<JsonElement> { Run("Oasis"), Run(" • "), Run("The Album", "MPREb_x"), Run(" • "), Run("3:05") };
        var filtered = Parse.SongInfoOf(unlinked, skipTypeSpec: true);
        Assert.Equal([new ArtistRef("Oasis")], filtered.Artists);
        Assert.Null(filtered.TypeText);
        // Unfiltered rows always start with the kind, in whatever language: any first word is skipped there.
        var localized = new List<JsonElement> { Run("गाना"), Run(" • "), Run("Oasis") };
        Assert.Equal([new ArtistRef("Oasis")], Parse.SongInfoOf(localized, skipTypeSpec: true, anyTypeWord: true).Artists);
    }

    [Fact]
    public void HostileNumbersDoNotTrap()
    {
        var json = Json.Parse("""{"big": 1e300, "neg": -5.7, "frac": 2.5, "int": 42}""");
        Assert.Null(json.At("big").Int());
        Assert.NotNull(json.At("big").Text());
        Assert.Equal(-5, json.At("neg").Int());
        Assert.Equal("2.5", json.At("frac").Text());
        Assert.Equal("42", json.At("int").Text());
        static JsonElement Tile(JsonNode color) => Obj(
            ("buttonText", Obj(("runs", Arr(Obj(("text", "Chill")))))),
            ("solid", Obj(("leftStripeColor", color)))).El();
        Assert.Null(Parse.NavigationChip(Tile(-1))!.ColorHex);
        Assert.Null(Parse.NavigationChip(Tile(1e30))!.ColorHex);
        Assert.Equal(0xFF9800, Parse.NavigationChip(Tile((double)0xFFFF_9800L))!.ColorHex);
        Assert.Null(Parse.SearchFilterOf("EgWKAQ"));
        Assert.Null(Parse.SearchFilterOf(""));
        Assert.Null(Parse.SearchFilterOf("!!!"));
    }

    [Fact]
    public void TheJsonReaderIsStrict()
    {
        // A web page where JSON was expected must not parse as a stray value.
        foreach (var text in new[] { "<html>", "{\"a\": foo}", "[1, 2, nope]", "", "{\"a\": 1} trailing", "NaN", "007" })
        {
            Assert.ThrowsAny<JsonException>(() => Json.Parse(text));
        }
        Assert.True(JsonElement.DeepEquals(((JsonNode)3).El(), Json.Parse("3")));
        Assert.True(JsonElement.DeepEquals(
            Obj(("a", Arr(1, 2.5, true, null, "x"))).El(), Json.Parse("""{"a": [1, 2.5, true, null, "x"]}""")));
    }

    private static JsonObject Row(string id) => Obj(("musicResponsiveListItemRenderer", Obj(
        ("flexColumns", Arr(Obj(("musicResponsiveListItemFlexColumnRenderer",
            Obj(("text", Obj(("runs", Arr(Obj(("text", $"Song {id}"))))))))))),
        ("playlistItemData", Obj(("videoId", id))))));

    private static JsonArray Next(string token) => Arr(Obj(("nextContinuationData", Obj(("continuation", token)))));

    [Fact]
    public void OneListPageScrollsOnThroughThePage()
    {
        // A library tab: one shelf whose token is on the shelf, not on the section list.
        var list = Obj(("contents", Arr(Row("a"), Row("b"))), ("continuations", Next("NEXT1")));
        var page = Parse.BrowsePageOf(Tab(Obj(("musicShelfRenderer", list))).El());
        Assert.Single(page.Shelves);
        Assert.Equal("NEXT1", page.Continuation);

        var more = Parse.BrowseContinuation(Obj(("continuationContents", Obj(("musicShelfContinuation",
            Obj(("contents", Arr(Row("c"), Row("d"))), ("continuations", Next("NEXT2"))))))).El())!;
        Assert.Equal("NEXT2", more.Continuation);
        var shelf = Assert.Single(more.Shelves);
        Assert.Equal(ShelfLayout.List, shelf.Layout);
        Assert.Equal(["c", "d"], shelf.Items.Select(i => i.AsSong?.VideoId));
        Assert.NotEqual(page.Shelves[0].Id, shelf.Id);

        var grid = Parse.BrowseContinuation(Obj(("continuationContents", Obj(("gridContinuation", Obj(("items", Arr(
            Obj(("musicTwoRowItemRenderer", Obj(
                ("title", Obj(("runs", Arr(Obj(("text", "An album")))))),
                ("navigationEndpoint", Obj(("browseEndpoint", Obj(("browseId", "MPREb_x"))))))))))))))).El())!;
        Assert.Equal(ShelfLayout.Grid, grid.Shelves[0].Layout);
        Assert.Equal("MPREb_x", grid.Shelves[0].Items[0].AsAlbum?.Id);
        Assert.Null(grid.Continuation);
    }

    [Fact]
    public void TwoColumnPagesReadBothLists()
    {
        static JsonObject Carousel(string title, string album) => Obj(("musicCarouselShelfRenderer", Obj(
            ("header", Obj(("musicCarouselShelfBasicHeaderRenderer", Obj(("title", Obj(("runs", Arr(Obj(("text", title)))))))))),
            ("contents", Arr(Obj(("musicTwoRowItemRenderer", Obj(
                ("title", Obj(("runs", Arr(Obj(("text", "An album")))))),
                ("navigationEndpoint", Obj(("browseEndpoint", Obj(("browseId", album)))))))))))));
        // Shelves in the tab, more in `secondaryContents`, the token on the secondary list.
        var header = Obj(("musicResponsiveHeaderRenderer", Obj(("title", Runs("Header")))));
        var tabs = Tabs(header, Carousel("In the tab", "MPREb_a"));
        var secondary = Obj(
            ("contents", Arr(Carousel("Secondary", "MPREb_b"))),
            ("continuations", Next("MORE")));
        var columns = Obj(("tabs", tabs), ("secondaryContents", Obj(("sectionListRenderer", secondary))));
        var response = Obj(("contents", Obj(("twoColumnBrowseResultsRenderer", columns)))).El();
        var page = Parse.BrowsePageOf(response);
        Assert.Equal(["In the tab", "Secondary"], page.Shelves.Select(s => s.Title));
        Assert.Equal("MORE", page.Continuation);
        Assert.Equal("Header", page.Title);
    }

    private static readonly (string, JsonNode?) ArtistPageType = ("browseEndpointContextSupportedConfigs",
        Obj(("browseEndpointContextMusicConfig", Obj(("pageType", "MUSIC_PAGE_TYPE_ARTIST")))));

    [Fact]
    public void IdConventions()
    {
        Assert.Equal("VLPLabc", Parse.PlaylistBrowseId("PLabc"));
        Assert.Equal("VLPLabc", Parse.PlaylistBrowseId("VLPLabc"));
        Assert.Equal("VLLM", Parse.PlaylistBrowseId("LM"));
        Assert.Equal("VLPLabc", Parse.PlaylistBrowseId("MPSPPLabc"));
        Assert.Equal("UCabc", Parse.ArtistBrowseId("MPLAUCabc"));
        Assert.Equal("UCabc", Parse.ArtistBrowseId("UCabc"));
        // A channel section ("Live performances") opens with `browse`, the channel itself with `artist(id:)`.
        var section = Obj(("browseEndpoint", Obj(("browseId", "UCabc"), ("params", "6gP"), ArtistPageType))).El();
        Assert.Equal(PageType.Generic, Parse.MoreEndpoint(section)?.PageType);
        Assert.Equal(PageType.Artist, Parse.BrowseEndpointIn(section)?.PageType);
        var channel = Obj(("browseEndpoint", Obj(("browseId", "UCabc"), ArtistPageType))).El();
        Assert.Equal(new BrowseEndpoint("UCabc", PageType: PageType.Artist), Parse.MoreEndpoint(channel));
    }

    [Fact]
    public void UnknownRenderersAreSkipped()
    {
        static JsonObject Item(params (string Key, JsonNode? Value)[] pairs) =>
            Obj(("musicTwoRowItemRenderer", Obj(pairs)));
        var album = Item(
            ("title", Runs("An album")),
            ("navigationEndpoint", Obj(("browseEndpoint", Obj(("browseId", "MPREb_abc"))))),
            ("subtitle", Runs("Album", " • ", "2024")));
        var mixed = Obj(
            ("header", Obj(("musicCarouselShelfBasicHeaderRenderer", Obj(("title", Runs("Mixed")))))),
            ("contents", Arr(
                Obj(("musicFutureItemRenderer", Obj(("title", "?")))),
                Item(("title", Runs("No link"))),
                album)));
        var response = Tab(
            Obj(("musicBrandNewShelfRenderer", Obj(("contents", Arr(Obj(("x", 1))))))),
            Obj(("musicCarouselShelfRenderer", mixed)),
            Obj(("musicCarouselShelfRenderer", Obj(("contents", "not an array"))))).El();
        var page = Parse.BrowsePageOf(response);
        var shelf = Assert.Single(page.Shelves);
        Assert.Equal(
            [new MusicItem.OfAlbum(new AlbumItem(Id: "MPREb_abc", Title: "An album", Year: "2024", TypeText: "Album"))],
            shelf.Items);
        Assert.Empty(Parse.BrowsePageOf(Obj(("unexpected", true)).El()).Shelves);
        Assert.Null(Parse.AlbumPageOf(default, "x"));
        Assert.Null(Parse.WatchQueueOf(Obj(("contents", 3)).El(), new WatchEndpoint(VideoId: "a")));
    }

    [Fact]
    public void ArtworkPrefixesSchemeAndSorts()
    {
        var artwork = Parse.ArtworkList(Obj(("thumbnails", Arr(
            Obj(("url", "//yt3.ggpht.com/a=s176"), ("width", 176), ("height", 176)),
            Obj(("url", "https://yt3.ggpht.com/a=s88"), ("width", 88), ("height", 88)),
            Obj(("url", ""), ("width", 1), ("height", 1))))).El());
        Assert.Equal([88, 176], artwork.Thumbnails.Select(t => t.Width));
        Assert.Equal("https://yt3.ggpht.com/a=s176", artwork.Thumbnails[1].Url);
    }

    [Fact]
    public void BootstrapReadsYtcfg()
    {
        var html = """
            <script>ytcfg.set({"CSI_SERVICE_NAME":"youtube_music","X":"a}b\"c"});</script>
            <script nonce="n">ytcfg.set({"INNERTUBE_CLIENT_VERSION":"1.20261110.04.00","VISITOR_DATA":"CgtAbc%3D%3D","N":{"o":1}}); window.x = {};</script>
            """;
        var (clientVersion, visitorData) = BootstrapSessionProvider.ParseConfig(html);
        Assert.Equal("1.20261110.04.00", clientVersion);
        Assert.Equal("CgtAbc%3D%3D", visitorData);
        Assert.Null(BootstrapSessionProvider.ParseConfig("<html>consent</html>").ClientVersion);
    }

    private static JsonObject Runs(params string[] texts) =>
        Obj(("runs", Arr([.. texts.Select(text => Obj(("text", text)))])));

    private static JsonArray Tabs(params JsonNode[] sections)
    {
        var list = Obj(("sectionListRenderer", Obj(("contents", Arr(sections)))));
        return Arr(Obj(("tabRenderer", Obj(("content", list)))));
    }

    private static JsonObject Tab(params JsonNode[] sections) =>
        Obj(("contents", Obj(("singleColumnBrowseResultsRenderer", Obj(("tabs", Tabs(sections)))))));
}
