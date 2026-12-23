using BoomBoom.Core;
using BoomBoom.Logic.Pages;
using Xunit;

namespace BoomBoom.Logic.Tests.Pages;

internal sealed class FakeNavigator : INavigator
{
    public List<Route> Opened { get; } = [];
    public List<string> Notes { get; } = [];
    public List<IReadOnlyList<Song>> Saved { get; } = [];
    public bool CanGoBack => false;
    public void Open(Route route) => Opened.Add(route);
    public void Back() { }
    public void Reload() { }
    public void OpenEndpoint(BrowseEndpoint endpoint, string? title = null) => Opened.Add(Route.Of(endpoint, title));
    public void OpenItem(MusicItem item) { }
    public void OpenNowPlaying() { }
    public void CloseNowPlaying() { }
    public void ShowPanel(SidePanel? panel) { }
    public void OpenEqualizer() { }
    public void SignIn() { }
    public void SaveToPlaylist(IReadOnlyList<Song> songs) => Saved.Add(songs);
    public void Notify(string message) => Notes.Add(message);
}

public class PagesTests
{
    private readonly TestLoop loop = new();

    [Fact]
    public void BackLeadsThroughTheSectionsAndALinkClickedTwiceOpensOnce()
    {
        var history = new PageHistory(new Route.Home());
        Assert.False(history.Back());
        Assert.True(history.Open(new Route.Album("a")));
        Assert.False(history.Open(new Route.Album("a", new AlbumItem("a", "Known"))));
        Assert.Equal(new Route.Home(), history.Section);
        history.Open(new Route.Downloads());
        history.Open(new Route.Playlist("VLPL1"));
        Assert.False(history.Open(new Route.Playlist("PL1")));
        Assert.Equal(new Route.Downloads(), history.Section);
        Assert.True(history.Back());
        Assert.True(history.Back());
        Assert.Equal("album:a", history.Current.Key);
        Assert.Equal(new Route.Home(), history.Section);
    }

    [Fact]
    public void AnotherSearchTakesThePlaceOfTheOneShown()
    {
        var history = new PageHistory(new Route.Home());
        history.Open(new Route.Search("one"));
        Assert.True(history.Open(new Route.Search("two")));
        Assert.Equal(new Route.Search("two"), history.Current);
        history.Back();
        Assert.Equal(new Route.Home(), history.Current);
    }

    [Theory]
    [InlineData("home", "home")]
    [InlineData("albums", "albums")]
    [InlineData("library", "playlists")]
    [InlineData("album:MPREb_velour", "album:MPREb_velour")]
    [InlineData("playlist:VLPLbb_tenthousand", "playlist:PLbb_tenthousand")]
    [InlineData("search:low orbit", "search")]
    [InlineData("album", null)]
    [InlineData("nonsense", null)]
    [InlineData(null, null)]
    public void PagesByTheirName(string? text, string? key) => Assert.Equal(key, Route.Parse(text)?.Key);

    [Fact]
    public void EveryNumberedSectionHasItsOwnRow()
    {
        Assert.Equal(9, Route.Numbered.Count);
        Assert.Equal(9, Route.Numbered.Select(it => it.Key).Distinct().Count());
        Assert.All(Route.Numbered, it => Assert.Equal(it, Route.Parse(it.Name)));
    }

    [Fact]
    public void AToggleSendsOneRequestAtATimeAndTheLastTapWins()
    {
        var (toggle, send) = new OptimisticToggle(false).Flip();
        Assert.True(send);
        (toggle, send) = toggle.Flip();
        Assert.Null(send);
        Assert.False(toggle.IsOn);
        (toggle, send) = toggle.Answered(true);
        Assert.False(send);
        (toggle, send) = toggle.Answered(false);
        Assert.True(toggle.IsOn);
        Assert.Null(send);
    }

    [Theory]
    [InlineData(600)]
    [InlineData(860)]
    [InlineData(1237)]
    [InlineData(2500)]
    public void CardsFillTheRoomExactlyAndNoneIsCut(double room)
    {
        foreach (var (card, gap) in new[] { ShelfSizes.Cards(room, 20, 150), ShelfSizes.Tall(room, 20) })
        {
            var count = Math.Round((room + gap) / (card + gap));
            Assert.Equal(room, card * count + gap * (count - 1), 6);
            Assert.True(gap >= 20);
        }
        var grid = ShelfSizes.Grid(room, 12, 160);
        Assert.True(grid.Card * grid.Columns + 12 * (grid.Columns - 1) <= room);
    }

    [Fact]
    public void SecondLinesNameTheKindOnlyWhereItIsNeeded()
    {
        var song = new MusicItem.OfSong(new Song("v", "Title", [new ArtistRef("A"), new ArtistRef("B")]));
        Assert.Equal("Song • A & B", song.SecondLine(showsKind: true));
        Assert.Equal("A & B", song.SecondLine(showsKind: false));
        Assert.Equal("Playlist", new MusicItem.OfPlaylist(new PlaylistItem("p", "P")).SecondLine(showsKind: false));
        Assert.Equal("Start radio from a song", ItemTexts.SentenceCased("START RADIO FROM A SONG"));
        Assert.Equal(["0:07", "3:45", "1:02:03", "0:00"], new[] { 7.9, 225, 3723, double.NaN }.Select(ItemTexts.Time));
    }

    [Fact]
    public void ASongOfAListPlaysTheListAndALoneOneItsRadio() => loop.Run(() =>
    {
        var api = new PreviewMusicApi(loop);
        var services = AppServices.Preview(api, PreviewMusicApi.Account, time: loop);
        var navigator = new FakeNavigator();
        var actions = new ItemActions(services, navigator);
        var tracks = api.Catalog.TracksByAlbum["MPREb_velour"];
        actions.Tap(new MusicItem.OfSong(tracks[2]), new PlayContext.List(() => tracks, null));
        Assert.Equal(tracks[2].VideoId, services.Player.Current?.VideoId);
        Assert.Equal(tracks.Count(it => it.IsAvailable), services.Player.Queue.Count);
        actions.Tap(new MusicItem.OfSong(tracks[0]));
        loop.Advance(1000);
        Assert.Equal(tracks[0].VideoId, services.Player.Current?.VideoId);
        Assert.Contains(api.Log, it => it.StartsWith("watchQueue:" + tracks[0].VideoId));
        actions.Tap(new MusicItem.OfAlbum(api.Catalog.AllAlbums[0]));
        Assert.Equal("album:" + api.Catalog.AllAlbums[0].Id, navigator.Opened.Single().Key);
    });

    [Fact]
    public void AnAlbumThatCannotBeFetchedIsTold() => loop.Run(() =>
    {
        var api = new PreviewMusicApi(loop, failsBrowsing: true);
        var navigator = new FakeNavigator();
        new ItemActions(AppServices.Preview(api, time: loop), navigator).Play(new MusicItem.OfAlbum(api.Catalog.AllAlbums[0]));
        loop.Advance(1000);
        Assert.Contains("Check your connection", navigator.Notes.Single());
    });

    [Fact]
    public void ARefusedLikeIsPutBackUnlessANewerOneCame() => loop.Run(() =>
    {
        var refused = true;
        var api = new PreviewMusicApi(loop, delayOverride: (_, _) => TimeSpan.FromMilliseconds(300), failOverride: (call, _) => call == "rate" && refused);
        var changes = new SongChanges(AppServices.Preview(api, PreviewMusicApi.Account, time: loop));
        var song = api.Catalog.AllSongs[1];
        changes.SetLike(song, LikeStatus.Like);
        Assert.Equal(LikeStatus.Like, changes.LikeOf(song));
        loop.Advance(1000);
        Assert.Equal(LikeStatus.Indifferent, changes.LikeOf(song));

        changes.SetLike(song, LikeStatus.Like);
        changes.SetLike(song, LikeStatus.Dislike);
        loop.Advance(350);
        refused = false;
        loop.Advance(1000);
        Assert.Equal(LikeStatus.Dislike, changes.LikeOf(song));
        Assert.Equal(["LIKE", "LIKE", "DISLIKE"], api.Log.Where(it => it.StartsWith("rate:")).Select(it => it.Split('|')[1]));
    });

    [Fact]
    public void ALongPlaylistIsGatheredWholeAndACancelledOneIsNot() => loop.Run(() =>
    {
        var api = new PreviewMusicApi(loop);
        var store = AppServices.Preview(api, time: loop).Downloads;
        var notes = new List<string>();
        var collector = new DownloadCollector(api, store, notes.Add);
        collector.Download(CollectionKind.Playlist, "VLPLbb_focusflow");
        Assert.True(collector.IsCollecting("PLbb_focusflow"));
        loop.Advance(5000);
        Assert.False(collector.IsCollecting("PLbb_focusflow"));
        Assert.Equal("PLbb_focusflow", store.Collections.Single().Id);
        Assert.True(store.Collections.Single().SongIds.Count > 60);
        Assert.IsType<DownloadItem.Status.Downloaded>(
            new DownloadMarks(store).Of(new MusicItem.OfPlaylist(new PlaylistItem("VLPLbb_focusflow", ""))));

        collector.Download(CollectionKind.Playlist, "PLbb_indielift");
        loop.Advance(150);
        collector.Cancel("PLbb_indielift");
        loop.Advance(5000);
        Assert.Single(store.Collections);
        Assert.Empty(notes);

        collector.Download(CollectionKind.Playlist, PreviewCatalog.LongPlaylistId);
        loop.Advance(5000);
        Assert.Contains("longer than 1000 songs", notes.Single());
    });

    [Fact]
    public void TheSidebarShowsTheActiveAccountsOwnPlaylistsOnly() => loop.Run(() =>
    {
        var sidebar = new SidebarPlaylists(new PreviewMusicApi(loop));
        _ = sidebar.LoadAsync(true, 1);
        loop.Advance(1000);
        Assert.Contains(sidebar.State.Value, it => it.Id == PreviewCatalog.LongPlaylistId);
        Assert.DoesNotContain(sidebar.State.Value, it => it.Id == "LM");
        _ = sidebar.LoadAsync(true, 2);
        Assert.Empty(sidebar.State.Value);
        _ = sidebar.LoadAsync(false, 3);
        loop.Advance(1000);
        Assert.Empty(sidebar.State.Value);
    });

    [Fact]
    public void ThePreviewHasTenThousandSongsAndCoversOfItsOwn() => loop.Run(async () =>
    {
        var page = await new PreviewMusicApi(loop).PlaylistAsync(PreviewCatalog.LongPlaylistId);
        Assert.Equal(10_000, page.Tracks.Select(it => it.VideoId).Distinct().Count());
        Assert.Null(page.Continuation);
        var picture = PreviewArt.Draw(page.Tracks[0].Artwork.Url(80)!);
        Assert.Equal(24 * 24 * 4, picture!.Value.Pixels.Length);
        Assert.Null(PreviewArt.Draw("https://example.com/a.jpg"));
    });
}
