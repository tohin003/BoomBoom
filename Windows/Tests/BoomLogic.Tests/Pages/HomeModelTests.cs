using BoomBoom.Core;
using BoomBoom.Logic.Pages;
using Xunit;

namespace BoomBoom.Logic.Tests.Pages;

public class HomeModelTests
{
    private readonly TestLoop loop = new();

    private static IEnumerable<string> Ids(HomeModel model) => model.State.Value.Shelves.Select(it => it.Id);

    private PreviewMusicApi Api(Func<string, string, TimeSpan?>? delays = null, Func<string, string, bool>? fails = null) =>
        new(loop, delayOverride: delays, failOverride: fails);

    private void Until(Func<bool> isDone) => Assert.True(loop.Eventually(isDone));

    [Fact]
    public void LoadsTheFeedAndItsChips() => loop.Run(() =>
    {
        var model = new HomeModel(Api());
        model.Sync(0);
        Assert.IsType<LoadState<Paged<IReadOnlyList<Shelf>>>.Loading>(model.State.Value.Feed);
        Until(() => model.State.Value.Feed.IsLoaded);
        Assert.Equal("quick", Ids(model).First());
        Assert.Equal(10, model.State.Value.Chips.Count);
        Assert.IsType<MoreState.Ready>(model.State.Value.More);
    });

    [Fact]
    public void AFailureIsToldAndRetryLoads() => loop.Run(() =>
    {
        var fails = true;
        var model = new HomeModel(Api(fails: (_, _) => fails));
        model.Sync(0);
        Until(() => model.State.Value.Feed is LoadState<Paged<IReadOnlyList<Shelf>>>.Failed);
        Assert.Contains("Check your connection", ((LoadState<Paged<IReadOnlyList<Shelf>>>.Failed)model.State.Value.Feed).Message);
        fails = false;
        model.Retry();
        Until(() => model.State.Value.Feed.IsLoaded);
    });

    [Fact]
    public void ComingBackAfterAFailureAsksAgainAndAfterSuccessDoesNot() => loop.Run(() =>
    {
        var fails = true;
        var api = Api(fails: (_, _) => fails);
        var model = new HomeModel(api);
        model.Sync(0);
        Until(() => model.State.Value.Feed is LoadState<Paged<IReadOnlyList<Shelf>>>.Failed);
        fails = false;
        model.Sync(0);
        Until(() => model.State.Value.Feed.IsLoaded);
        model.Sync(0);
        loop.Advance(1000);
        Assert.Equal(2, api.Log.Count(it => it.StartsWith("home:")));
    });

    [Fact]
    public void AnotherAccountGetsItsOwnFeedFromTheStart() => loop.Run(() =>
    {
        var model = new HomeModel(Api());
        model.Sync(0);
        Until(() => model.State.Value.Feed.IsLoaded);
        model.Select(model.State.Value.Chips[0]);
        Until(() => model.State.Value.Feed.IsLoaded);
        model.Sync(1);
        Assert.Empty(model.State.Value.Shelves);
        Assert.Null(model.State.Value.SelectedChip);
        Until(() => model.State.Value.Feed.IsLoaded);
        Assert.Contains(model.State.Value.Shelves, it => it.Title == "Listen again");
    });

    [Fact]
    public void AContinuationForTheOldChipIsDropped() => loop.Run(() =>
    {
        var model = new HomeModel(Api((call, _) => TimeSpan.FromMilliseconds(call == "browseContinuation" ? 250 : 20)));
        model.Sync(0);
        Until(() => model.State.Value.Feed.IsLoaded);
        model.LoadMore();
        model.Select(model.State.Value.Chips[0]);
        loop.Advance(1000);
        Assert.DoesNotContain("fresh-1", Ids(model));
        Assert.IsType<MoreState.Ready>(model.State.Value.More);
    });

    [Fact]
    public void OnlyTheNewestChipIsShownHoweverLateTheOthersAnswer() => loop.Run(() =>
    {
        var model = new HomeModel(Api((_, input) => TimeSpan.FromMilliseconds(input == "Energize" ? 500 : 50)));
        model.Sync(0);
        Until(() => model.State.Value.Feed.IsLoaded);
        model.Select(model.State.Value.Chips[0]);
        model.Select(model.State.Value.Chips[1]);
        loop.Advance(1000);
        Assert.Contains(model.State.Value.Shelves, it => it.Title == "Relax favourites");
    });

    [Fact]
    public void TheSelectedChipAgainGoesBackToTheDefaultFeed() => loop.Run(() =>
    {
        var model = new HomeModel(Api());
        model.Sync(0);
        Until(() => model.State.Value.Feed.IsLoaded);
        model.Select(model.State.Value.Chips[2]);
        Assert.Equal("Workout", model.State.Value.SelectedChip?.Title);
        Until(() => model.State.Value.Feed.IsLoaded);
        model.Select(model.State.Value.Chips[2]);
        Assert.Null(model.State.Value.SelectedChip);
        Until(() => model.State.Value.Shelves.Any(it => it.Title == "Listen again"));
    });

    [Fact]
    public void MoreShelvesJoinUntilTheEndAndAFailedPartCanBeAskedAgain() => loop.Run(() =>
    {
        var fails = true;
        var model = new HomeModel(Api(fails: (call, _) => call == "browseContinuation" && fails));
        model.Sync(0);
        Until(() => model.State.Value.Feed.IsLoaded);
        model.LoadMore();
        model.LoadMore();
        Until(() => model.State.Value.More is MoreState.Failed);
        Assert.Equal(8, model.State.Value.Shelves.Count);
        fails = false;
        model.LoadMore();
        Until(() => model.State.Value.More is MoreState.Ready);
        model.LoadMore();
        Until(() => model.State.Value.More is MoreState.End);
        Assert.Equal(["fresh-1", "covers-1", "live-2", "long-2"], Ids(model).Skip(8));
    });

    [Fact]
    public void ARefreshKeepsTheShelvesAlsoWhenItFails() => loop.Run(async () =>
    {
        var fails = false;
        var model = new HomeModel(Api(fails: (_, _) => fails));
        model.Sync(0);
        Until(() => model.State.Value.Feed.IsLoaded);
        fails = true;
        var refresh = model.RefreshAsync();
        Assert.Equal(8, model.State.Value.Shelves.Count);
        await refresh;
        Assert.Equal(8, model.State.Value.Shelves.Count);
    });

    [Fact]
    public void ACancelledRequestOfTheNetworksOwnIsAFailure() => loop.Run(async () =>
    {
        var slot = new RequestSlot();
        Exception? told = null;
        // What HttpClient throws at the end of its time limit.
        await slot.StartAsync<int>(_ => throw new TaskCanceledException(), _ => { }, error => told = error);
        Assert.NotNull(told);
        Assert.False(slot.IsBusy);
    });
}

public class TopPicksTests
{
    private static readonly PreviewCatalog Catalog = new();
    private static readonly IReadOnlyList<Song> Songs = Catalog.Songs(3, 20);

    private static Shelf Of(string id, params IEnumerable<MusicItem> items) => new(id, "Shelf " + id, ShelfLayout.Carousel, Items: [.. items]);
    private static MusicItem Item(Song song) => new MusicItem.OfSong(song);
    private static IReadOnlyList<Listen> Top => [.. Songs.TakeLast(6).Select((it, index) => new Listen(it, 9 - index, index))];
    private static IEnumerable<string> VideoIds(IReadOnlyList<TopPick> picks) => picks.OfType<TopPick.Item>().Select(it => it.Music.AsSong!.VideoId);

    [Fact]
    public void TheListenersCardThenEachShelfsLeadUnderTheShelfsTitle()
    {
        IReadOnlyList<Shelf> feed = [.. Enumerable.Range(0, 5).Select(it => Of($"{it}", Songs.Skip(it * 3).Take(3).Select(Item)))];
        var picks = TopPicks.Choose(feed, Top);
        Assert.Equal(Top.Take(4).Select(it => it.Song), Assert.IsType<TopPick.MostPlayed>(picks[0]).Songs);
        Assert.Equal(feed.Select(it => it.Title), picks.Skip(1).Select(it => it.Caption));
        Assert.Equal(feed.Select(it => it.Items[0]), picks.OfType<TopPick.Item>().Select(it => it.Music));
        Assert.DoesNotContain(TopPicks.Choose(feed, []), it => it is TopPick.MostPlayed);
        Assert.Single(TopPicks.Choose([], Top));
        Assert.Empty(TopPicks.Choose([], []));
    }

    [Fact]
    public void NoCardTwice()
    {
        var picks = TopPicks.Choose(
            [Of("a", Item(Songs[0]), Item(Songs[1])), Of("b", Item(Songs[0]), Item(Songs[2])), Of("c", Item(Songs[0])), Of("d", Item(Songs[3]))], []);
        Assert.Equal([Songs[0].VideoId, Songs[2].VideoId, Songs[3].VideoId], VideoIds(picks));
    }

    [Fact]
    public void OnlyPlayableSongsOfShelvesThatRecommendAndAtMostEight()
    {
        var gone = Songs[5] with { IsAvailable = false };
        var picks = TopPicks.Choose(
            [Of("text", Item(Songs[4])) with { Layout = ShelfLayout.Text }, Of("top", Item(Songs[4])) with { Layout = ShelfLayout.TopResult }, Of("gone", Item(gone), Item(Songs[6]))], []);
        Assert.Equal([Songs[6].VideoId], VideoIds(picks));
        IReadOnlyList<Shelf> many = [.. Enumerable.Range(0, 12).Select(it => Of($"m{it}", Item(Songs[it])))];
        Assert.Equal(TopPicks.Limit, TopPicks.Choose(many, Top).Count);
        Assert.Equal(TopPicks.Limit, TopPicks.Choose(many, []).Count);
    }
}
