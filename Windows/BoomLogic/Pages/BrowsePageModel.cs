using BoomBoom.Core;

namespace BoomBoom.Logic.Pages;

/// <summary>What a page of shelves loads.</summary>
public abstract record BrowseSource
{
    private BrowseSource() { }

    public sealed record Endpoint(BrowseEndpoint Target) : BrowseSource;
    public sealed record Charts(string? Country) : BrowseSource;
    public sealed record Explore : BrowseSource;
}

public abstract record BrowseShelves
{
    private BrowseShelves() { }

    /// <summary>A chip was chosen: its shelves are on their way, under the title and chips that stay.</summary>
    public sealed record Switching : BrowseShelves;
    public sealed record Shown(Paged<IReadOnlyList<Shelf>> List) : BrowseShelves;
}

/// <summary>The loaded page: its title and chips, then the shelves.</summary>
public sealed record BrowseContent(string? Title, IReadOnlyList<Chip> Chips, BrowseShelves Shelves);

public sealed record BrowseState(BrowseSource Source, LoadState<BrowseContent> Page)
{
    public BrowseContent? Content => Page is LoadState<BrowseContent>.Loaded loaded ? loaded.Value : null;

    /// <summary>The chip shown as chosen.</summary>
    public Chip? Selected(IReadOnlyList<Chip> chips) => Source switch
    {
        BrowseSource.Charts charts => chips.FirstOrDefault(it => it.Endpoint?.Params == (charts.Country ?? "ZZ"))
            ?? chips.FirstOrDefault(it => it.IsSelected),
        BrowseSource.Endpoint shown => chips.FirstOrDefault(it => it.Endpoint == shown.Target) ?? chips.FirstOrDefault(it => it.IsSelected),
        _ => chips.FirstOrDefault(it => it.IsSelected),
    };
}

/// <summary>A page of shelves: Explore, Charts or any endpoint.</summary>
public sealed class BrowsePageModel(BrowseSource source, IMusicApi api)
{
    private enum Reload { Whole, KeepingContent, ShelvesOnly }

    /// <summary>The page itself: a chip, Retry or a refresh replaces the request out.</summary>
    private readonly RequestSlot page = new();
    /// <summary>The next part of the shelves on screen; dropped whenever they are replaced.</summary>
    private readonly RequestSlot more = new();

    public Observable<BrowseState> State { get; } = new(new BrowseState(source, new LoadState<BrowseContent>.Loading()));

    /// <summary>The first load, and again after a failure when the page comes back. A request already out is left to finish.</summary>
    public void LoadIfNeeded()
    {
        if (State.Value.Page.IsLoaded || page.IsBusy) return;
        _ = LoadAsync(Reload.Whole);
    }

    public Task RefreshAsync() => LoadAsync(Reload.KeepingContent);

    public void Retry() => _ = LoadAsync(Reload.Whole);

    /// <summary>A chip on the page (a country on Charts, a filter elsewhere).</summary>
    public void Select(Chip chip)
    {
        BrowseSource next;
        if (State.Value.Source is BrowseSource.Charts) next = new BrowseSource.Charts(chip.Endpoint?.Params);
        else if (chip.Endpoint is { } endpoint) next = new BrowseSource.Endpoint(endpoint);
        else return;
        State.Value = State.Value with { Source = next };
        _ = LoadAsync(Reload.ShelvesOnly);
    }

    public void LoadMore()
    {
        if (State.Value.Content is not { Shelves: BrowseShelves.Shown shown } content || shown.List.More.Askable is not { } token) return;
        Set(content, shown.List with { More = new MoreState.Loading(token) });
        _ = more.StartAsync(cancel => api.BrowseContinuationAsync(token, cancel),
            next => Answered(token, list => new(Loading.Appending(next.Shelves, list.Content), MoreState.Of(next.Continuation))),
            _ => Answered(token, list => list with { More = new MoreState.Failed(token) }));
    }

    private void Answered(string token, Func<Paged<IReadOnlyList<Shelf>>, Paged<IReadOnlyList<Shelf>>> change)
    {
        if (State.Value.Content is { Shelves: BrowseShelves.Shown shown } content && shown.List.More == new MoreState.Loading(token))
            Set(content, change(shown.List));
    }

    private void Set(BrowseContent content, Paged<IReadOnlyList<Shelf>> list) =>
        State.Value = State.Value with { Page = new LoadState<BrowseContent>.Loaded(content with { Shelves = new BrowseShelves.Shown(list) }) };

    private Task LoadAsync(Reload reload)
    {
        var source = State.Value.Source;
        var previous = State.Value.Content;
        if (reload == Reload.Whole || previous is null) Show(new LoadState<BrowseContent>.Loading());
        else if (reload == Reload.ShelvesOnly) Show(new LoadState<BrowseContent>.Loaded(previous with { Shelves = new BrowseShelves.Switching() }));
        return page.StartAsync(cancel => source switch
        {
            BrowseSource.Endpoint it => api.BrowseAsync(it.Target, cancel),
            BrowseSource.Charts it => api.ChartsAsync(it.Country, cancel),
            _ => api.ExploreAsync(cancel),
        }, loaded =>
        {
            var chips = loaded.Chips.Count == 0 && reload == Reload.ShelvesOnly ? previous?.Chips ?? [] : loaded.Chips;
            Show(new LoadState<BrowseContent>.Loaded(new(loaded.Title ?? previous?.Title, chips,
                new BrowseShelves.Shown(new(loaded.Shelves, MoreState.Of(loaded.Continuation))))));
        }, error =>
        {
            // A refresh that fails keeps shelves on screen, but not the wait left by a chip it replaced.
            if (reload == Reload.KeepingContent && State.Value.Content is { Shelves: BrowseShelves.Shown }) return;
            Show(new LoadState<BrowseContent>.Failed(Loading.UserMessage(error)));
        });
    }

    /// <summary>The only place the shelves are replaced. A load-more for the old shelves goes with them.</summary>
    private void Show(LoadState<BrowseContent> next)
    {
        more.Cancel();
        State.Value = State.Value with { Page = next };
    }
}

/// <summary>The mood and genre groups.</summary>
public sealed class MoodsModel(IMusicApi api)
{
    /// <summary>Retry or a refresh replaces the request out.</summary>
    private readonly RequestSlot request = new();

    public Observable<LoadState<IReadOnlyList<ChipGroup>>> State { get; } = new(new LoadState<IReadOnlyList<ChipGroup>>.Loading());

    public void LoadIfNeeded()
    {
        if (!State.Value.IsLoaded && !request.IsBusy) Load();
    }

    /// <summary>The tiles stay until the new ones arrive, and stay if that fails.</summary>
    public void Load()
    {
        if (!State.Value.IsLoaded) State.Value = new LoadState<IReadOnlyList<ChipGroup>>.Loading();
        _ = request.StartAsync(api.MoodsAndGenresAsync,
            groups => State.Value = new LoadState<IReadOnlyList<ChipGroup>>.Loaded(groups),
            error =>
            {
                if (!State.Value.IsLoaded) State.Value = new LoadState<IReadOnlyList<ChipGroup>>.Failed(Loading.UserMessage(error));
            });
    }
}

/// <summary>A mood's colour as the service gives it, darkened as far as white text needs to read on it (4.5 : 1).</summary>
public static class MoodTint
{
    /// <param name="share">How much of the colour's light, 0..1: the tile's far corner is darker.</param>
    public static (byte Red, byte Green, byte Blue) Of(int hex, double share = 1)
    {
        static double Linear(int part)
        {
            var value = part / 255.0;
            return value <= 0.04045 ? value / 12.92 : Math.Pow((value + 0.055) / 1.055, 2.4);
        }
        static byte Encoded(double value) =>
            (byte)Math.Floor(255 * (value <= 0.0031308 ? value * 12.92 : 1.055 * Math.Pow(value, 1 / 2.4) - 0.055));

        var (red, green, blue) = (Linear((hex >> 16) & 0xFF), Linear((hex >> 8) & 0xFF), Linear(hex & 0xFF));
        var luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue;
        // White is 1.05 / (luminance + 0.05) times as light: 4.6 at 0.178.
        var scale = share * (luminance > 0.178 ? 0.178 / luminance : 1);
        return (Encoded(red * scale), Encoded(green * scale), Encoded(blue * scale));
    }
}
