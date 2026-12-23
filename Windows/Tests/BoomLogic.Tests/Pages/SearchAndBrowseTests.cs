using BoomBoom.Core;
using BoomBoom.Logic.Pages;
using Xunit;

namespace BoomBoom.Logic.Tests.Pages;

public class SearchAndBrowseTests
{
    private readonly TestLoop loop = new();

    private PreviewMusicApi Api(Func<string, string, TimeSpan?>? delays = null, Func<string, string, bool>? fails = null) =>
        new(loop, delays: false, delayOverride: delays, failOverride: fails);

    private void Until(Func<bool> isDone) => Assert.True(loop.Eventually(isDone));

    private static int Asked(PreviewMusicApi api) => api.Log.Count(it => it.StartsWith("suggestions:"));

    [Fact]
    public void KeystrokesWithinThePauseAskOnceForTheLastWords() => loop.Run(() =>
    {
        var api = Api();
        var loader = new SuggestionLoader(api, loop);
        loader.Update("l");
        loop.Advance(100);
        loader.Update("lo");
        loop.Advance(100);
        loader.Update("low");
        loop.Advance(179);
        Assert.Equal(0, Asked(api));
        Assert.Equal("low", loader.State.Value.Pending);
        loop.Advance(2);
        Assert.Equal(["suggestions:low"], api.Log);
        Assert.Equal("low", loader.State.Value.Text);
        Assert.Null(loader.State.Value.Pending);
        Assert.NotEmpty(loader.Visible("low"));
    });

    [Fact]
    public void ASlowAnswerToOlderWordsNeverReplacesANewerOne() => loop.Run(() =>
    {
        var loader = new SuggestionLoader(Api(delays: (_, input) => TimeSpan.FromMilliseconds(input == "lo" ? 500 : 50)), loop);
        loader.Update("lo");
        loop.Advance(181);
        loader.Update("low");
        loop.Advance(231);
        Assert.Equal("low", loader.State.Value.Text);
        loop.Advance(1000);
        Assert.Equal("low", loader.State.Value.Text);
    });

    [Fact]
    public void WhileTheNextAnswerComesEarlierWordsThatStillFitStay() => loop.Run(() =>
    {
        var loader = new SuggestionLoader(Api(), loop);
        loader.Update("lo");
        loop.Advance(200);
        loader.Update("lon");
        var shown = loader.Visible("lon");
        Assert.NotEmpty(shown);
        Assert.All(shown, it => Assert.StartsWith("lon", Assert.IsType<SearchSuggestion.Query>(it).Suggestion.Text));
    });

    [Fact]
    public void ClearingTheFieldDropsWhatWasOnItsWay() => loop.Run(() =>
    {
        var api = Api();
        var loader = new SuggestionLoader(api, loop);
        loader.Update("juniper");
        loop.Advance(100);
        loader.Update("");
        loop.Advance(500);
        Assert.Empty(api.Log);
        Assert.Empty(loader.State.Value.Suggestions);
        Assert.Null(loader.State.Value.Pending);
    });

    [Fact]
    public void AFilterAppliesLoadsMoreAndASecondClickClearsIt() => loop.Run(() =>
    {
        var results = new ResultsLoader(Api());
        results.Search("juniper", null);
        Until(() => results.State.Value.Phase is ResultsPhase.Loaded);
        results.Select(SearchFilter.Songs);
        Assert.Equal(SearchFilter.Songs, results.State.Value.Filter);
        Until(() => results.State.Value.Phase is ResultsPhase.InList);
        var first = ((ResultsPhase.InList)results.State.Value.Phase).List.Content;
        results.LoadMore();
        results.LoadMore();
        Until(() => results.State.Value.More is not MoreState.Loading);
        var all = ((ResultsPhase.InList)results.State.Value.Phase).List.Content;
        Assert.True(all.Count > first.Count);
        Assert.Equal(all.Count, all.Select(it => it.Id).Distinct().Count());
        results.Select(SearchFilter.Songs);
        Assert.Null(results.State.Value.Filter);
        Until(() => results.State.Value.Phase is ResultsPhase.Loaded);
    });

    [Fact]
    public void ANewerSearchDropsTheAnswerToAnOlderOne() => loop.Run(() =>
    {
        var results = new ResultsLoader(Api(delays: (_, input) => TimeSpan.FromMilliseconds(input.StartsWith("old") ? 1000 : 10)));
        results.Search("old", null);
        loop.Advance(100);
        results.Search("new", null);
        loop.Advance(2000);
        Assert.Equal("new", Assert.IsType<ResultsPhase.Loaded>(results.State.Value.Phase).Page.Query);
    });

    [Fact]
    public void RecentSearchesAreKeptNewestFirstAndRemovable() => loop.Run(() =>
    {
        var storage = new InMemoryKeyValueStore();
        var recents = new RecentSearches(storage);
        for (var i = 0; i < 25; i++) recents.Add($"words {i}");
        recents.Add(" Words 10 ");
        recents.Add("  ");
        Assert.Equal(RecentSearches.Limit, recents.All.Value.Count);
        Assert.Equal("Words 10", recents.All.Value[0]);
        recents.Remove("Words 10");
        Assert.Equal("words 24", new RecentSearches(storage).All.Value[0]);
        recents.Clear();
        Assert.Empty(new RecentSearches(storage).All.Value);
        storage.Set("search.recent", "{broken");
        Assert.Empty(new RecentSearches(storage).All.Value);
    });

    [Fact]
    public void ChartsLoadAnotherCountryUnderTheSameChips() => loop.Run(() =>
    {
        var model = new BrowsePageModel(new BrowseSource.Charts(null), Api(delays: (_, _) => TimeSpan.FromMilliseconds(50)));
        model.LoadIfNeeded();
        Until(() => model.State.Value.Page.IsLoaded);
        var chips = model.State.Value.Content!.Chips;
        Assert.Equal("ZZ", model.State.Value.Selected(chips)?.Endpoint?.Params);
        model.Select(chips.First(it => it.Title == "India"));
        Assert.IsType<BrowseShelves.Switching>(model.State.Value.Content!.Shelves);
        Until(() => model.State.Value.Content?.Shelves is BrowseShelves.Shown);
        Assert.Equal("IN", model.State.Value.Selected(model.State.Value.Content!.Chips)?.Endpoint?.Params);
    });

    [Fact]
    public void APageFailsRetriesAndLoadsMore() => loop.Run(() =>
    {
        var fails = true;
        var model = new BrowsePageModel(new BrowseSource.Endpoint(new BrowseEndpoint("FEmusic_new_releases")), Api(fails: (_, _) => fails));
        model.LoadIfNeeded();
        Until(() => model.State.Value.Page is LoadState<BrowseContent>.Failed);
        fails = false;
        model.Retry();
        Until(() => model.State.Value.Page.IsLoaded);
        int Count() => ((BrowseShelves.Shown)model.State.Value.Content!.Shelves).List.Content.Count;
        var before = Count();
        model.LoadMore();
        Until(() => Count() > before);
        fails = true;
        _ = model.RefreshAsync();
        loop.Advance(10);
        Assert.True(model.State.Value.Page.IsLoaded);
    });

    [Fact]
    public void MoodsLoadAndTheirColoursCarryWhiteText() => loop.Run(() =>
    {
        var model = new MoodsModel(Api());
        model.LoadIfNeeded();
        Until(() => model.State.Value.IsLoaded);
        foreach (var chip in ((LoadState<IReadOnlyList<ChipGroup>>.Loaded)model.State.Value).Value.SelectMany(it => it.Chips))
        {
            var (red, green, blue) = MoodTint.Of(chip.ColorHex ?? 0x777777);
            static double Linear(byte part) => part / 255.0 <= 0.04045 ? part / 255.0 / 12.92 : Math.Pow((part / 255.0 + 0.055) / 1.055, 2.4);
            var contrast = 1.05 / (0.2126 * Linear(red) + 0.7152 * Linear(green) + 0.0722 * Linear(blue) + 0.05);
            Assert.True(contrast >= 4.5, chip.Title);
        }
    });
}
