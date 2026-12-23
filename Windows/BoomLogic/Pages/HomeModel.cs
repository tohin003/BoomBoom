using BoomBoom.Core;

namespace BoomBoom.Logic.Pages;

/// <param name="SelectedChip">Null: the default feed.</param>
/// <param name="Feed">The shelves on screen and the next part of the feed.</param>
public sealed record HomeState(IReadOnlyList<Chip> Chips, Chip? SelectedChip, LoadState<Paged<IReadOnlyList<Shelf>>> Feed)
{
    /// <summary>The shelves on screen; none while they load or could not be loaded.</summary>
    public IReadOnlyList<Shelf> Shelves =>
        Feed is LoadState<Paged<IReadOnlyList<Shelf>>>.Loaded loaded ? loaded.Value.Content : [];

    public MoreState More => Feed is LoadState<Paged<IReadOnlyList<Shelf>>>.Loaded loaded ? loaded.Value.More : new MoreState.End();
}

/// <summary>Home's content: the feed for the selected chip, and more shelves as the listener scrolls.</summary>
public sealed class HomeModel(IMusicApi api)
{
    /// <summary>The feed itself: a chip, Retry or a refresh replaces the request out.</summary>
    private readonly RequestSlot feed = new();
    /// <summary>The next part of the shelves on screen; dropped whenever they are replaced.</summary>
    private readonly RequestSlot more = new();
    /// <summary>The session's revision the feed was loaded for.</summary>
    private int? knownRevision;

    public Observable<HomeState> State { get; } =
        new(new HomeState([], null, new LoadState<Paged<IReadOnlyList<Shelf>>>.Loading()));

    /// <summary>
    /// Called each time Home appears and whenever the active account changes: the feed is that account's, so a new
    /// account (or none) gets its own from the start, chips included.
    /// </summary>
    public void Sync(int revision)
    {
        var known = knownRevision;
        knownRevision = revision;
        if (known is null || known == revision)
        {
            LoadIfNeeded();
            return;
        }
        State.Value = State.Value with { SelectedChip = null };
        _ = LoadAsync(keepContent: false);
    }

    /// <summary>The first load, and again after a failure when Home comes back. A request already out is left to finish.</summary>
    public void LoadIfNeeded()
    {
        if (State.Value.Feed.IsLoaded || feed.IsBusy) return;
        _ = LoadAsync(keepContent: false);
    }

    /// <summary>The shelves stay (and keep loading more) until the new ones arrive, and stay if that fails.</summary>
    public Task RefreshAsync() => LoadAsync(keepContent: true);

    /// <summary>Loads the chip's feed; the selected chip again goes back to the default feed.</summary>
    public void Select(Chip chip)
    {
        State.Value = State.Value with { SelectedChip = chip.Title == State.Value.SelectedChip?.Title ? null : chip };
        _ = LoadAsync(keepContent: false);
    }

    public void Retry() => _ = LoadAsync(keepContent: false);

    public void LoadMore()
    {
        if (State.Value.More.Askable is not { } token) return;
        Show(State.Value.Shelves, new MoreState.Loading(token));
        _ = more.StartAsync(cancel => api.BrowseContinuationAsync(token, cancel),
            next => Show(Loading.Appending(next.Shelves, State.Value.Shelves), MoreState.Of(next.Continuation)),
            _ => Show(State.Value.Shelves, new MoreState.Failed(token)));
    }

    private Task LoadAsync(bool keepContent)
    {
        var chip = State.Value.SelectedChip;
        if (!keepContent || !State.Value.Feed.IsLoaded) Replace(new LoadState<Paged<IReadOnlyList<Shelf>>>.Loading());
        return feed.StartAsync(cancel => api.HomeAsync(chip, cancel), page =>
        {
            if (page.Chips.Count > 0) State.Value = State.Value with { Chips = page.Chips };
            Replace(Loaded(page.Shelves, MoreState.Of(page.Continuation)));
        }, error =>
        {
            if (!State.Value.Feed.IsLoaded) Replace(new LoadState<Paged<IReadOnlyList<Shelf>>>.Failed(Loading.UserMessage(error)));
        });
    }

    /// <summary>The only place the shelves are replaced. A load-more for the old shelves goes with them.</summary>
    private void Replace(LoadState<Paged<IReadOnlyList<Shelf>>> next)
    {
        more.Cancel();
        State.Value = State.Value with { Feed = next };
    }

    private void Show(IReadOnlyList<Shelf> shelves, MoreState next) => State.Value = State.Value with { Feed = Loaded(shelves, next) };

    private static LoadState<Paged<IReadOnlyList<Shelf>>> Loaded(IReadOnlyList<Shelf> shelves, MoreState next) =>
        new LoadState<Paged<IReadOnlyList<Shelf>>>.Loaded(new(shelves, next));
}
