using BoomBoom.Core;

namespace BoomBoom.Logic.Pages;

/// <summary>The items of one Library section, in the order YouTube Music lists them, and where the next part stands.</summary>
public sealed record LibraryContent(IReadOnlyList<MusicItem> Items, MoreState More)
{
    public IReadOnlyList<Song> Songs => [.. Items.Select(it => it.AsSong).OfType<Song>()];

    /// <summary>One flat list of the page's items. Playlists leave out "Liked music", which has its own row; repeats are
    /// dropped so that every row has an identity of its own.</summary>
    public static LibraryContent Of(BrowsePage page)
    {
        var seen = new HashSet<string>();
        return new([.. page.Shelves.SelectMany(it => it.Items)
            .Where(it => it.AsPlaylist?.Id != "LM" && seen.Add(it.Id))], MoreState.Of(page.Continuation));
    }

    /// <summary>Without <paramref name="playlists"/>: the one that carries My Top 100 is shown as that page only.</summary>
    public LibraryContent Hiding(IEnumerable<string> playlists)
    {
        var hidden = playlists.Select(PlaylistIndex.Plain).ToHashSet();
        return hidden.Count == 0 ? this
            : this with { Items = [.. Items.Where(it => it.AsPlaylist is not { } list || !hidden.Contains(PlaylistIndex.Plain(list.Id)))] };
    }
}

/// <summary>One Library section. An answer can never land in another account's list: a new account starts again.</summary>
public sealed class LibraryModel(LibrarySection section, IMusicApi api)
{
    private readonly RequestSlot load = new();
    private readonly RequestSlot more = new();
    private int? revision;

    public Observable<LoadState<LibraryContent>> State { get; } = new(new LoadState<LibraryContent>.Loading());

    /// <summary>Forgets everything when the active account changed since the last call: the library is that account's.</summary>
    public void Sync(int now)
    {
        if (now == revision) return;
        if (revision is not null)
        {
            load.Cancel();
            more.Cancel();
            State.Value = new LoadState<LibraryContent>.Loading();
        }
        revision = now;
    }

    /// <summary>The first load, and again after a failure when the page comes back. A request out is left to finish.</summary>
    public void LoadIfNeeded()
    {
        if (!State.Value.IsLoaded && !load.IsBusy) _ = StartAsync(keep: false);
    }

    /// <summary>The old items stay on screen until the new ones arrive.</summary>
    public Task RefreshAsync() => StartAsync(keep: true);

    public void Retry() => _ = StartAsync(keep: false);

    private Task StartAsync(bool keep)
    {
        more.Cancel();
        if (!keep || !State.Value.IsLoaded) State.Value = new LoadState<LibraryContent>.Loading();
        // A load-more that was dropped must be askable again.
        else if (State.Value is LoadState<LibraryContent>.Loaded { Value: { More: MoreState.Loading waiting } shown })
            State.Value = new LoadState<LibraryContent>.Loaded(shown with { More = new MoreState.Ready(waiting.Token) });
        return load.StartAsync(cancel => api.LibraryAsync(section, cancel),
            page => State.Value = new LoadState<LibraryContent>.Loaded(LibraryContent.Of(page)),
            error =>
            {
                if (!State.Value.IsLoaded) State.Value = new LoadState<LibraryContent>.Failed(Loading.UserMessage(error));
            });
    }

    public void LoadMore()
    {
        if (State.Value is not LoadState<LibraryContent>.Loaded loaded || loaded.Value.More.Askable is not { } token) return;
        State.Value = new LoadState<LibraryContent>.Loaded(loaded.Value with { More = new MoreState.Loading(token) });
        _ = more.StartAsync(cancel => api.BrowseContinuationAsync(token, cancel),
            page => Answered(token, now =>
            {
                var next = LibraryContent.Of(page);
                var known = now.Items.Select(it => it.Id).ToHashSet();
                return new([.. now.Items, .. next.Items.Where(it => known.Add(it.Id))], next.More);
            }),
            _ => Answered(token, now => now with { More = new MoreState.Failed(token) }));
    }

    private void Answered(string token, Func<LibraryContent, LibraryContent> change)
    {
        if (State.Value is LoadState<LibraryContent>.Loaded { Value: var now } && now.More == new MoreState.Loading(token))
            State.Value = new LoadState<LibraryContent>.Loaded(change(now));
    }
}

/// <summary>What the listener played, by day, and more days as they scroll.</summary>
public sealed class HistoryModel(IMusicApi api)
{
    private readonly RequestSlot feed = new();
    private readonly RequestSlot more = new();
    private int? revision;

    public Observable<LoadState<Paged<IReadOnlyList<Shelf>>>> State { get; } = new(new LoadState<Paged<IReadOnlyList<Shelf>>>.Loading());

    /// <summary>Forgets the history when the active account changed since the last call.</summary>
    public void Sync(int now)
    {
        if (now == revision) return;
        if (revision is not null)
        {
            feed.Cancel();
            more.Cancel();
            State.Value = new LoadState<Paged<IReadOnlyList<Shelf>>>.Loading();
        }
        revision = now;
    }

    public void LoadIfNeeded()
    {
        if (!State.Value.IsLoaded && !feed.IsBusy) _ = LoadAsync(keep: false);
    }

    public Task RefreshAsync() => LoadAsync(keep: true);

    public void Retry() => _ = LoadAsync(keep: false);

    private Task LoadAsync(bool keep)
    {
        more.Cancel();
        if (!keep || !State.Value.IsLoaded) State.Value = new LoadState<Paged<IReadOnlyList<Shelf>>>.Loading();
        return feed.StartAsync(api.HistoryAsync, page =>
        {
            more.Cancel();
            State.Value = new LoadState<Paged<IReadOnlyList<Shelf>>>.Loaded(
                new(ValueList.Of(page.Shelves.Where(it => it.Items.Count > 0)), MoreState.Of(page.Continuation)));
        }, error =>
        {
            if (!State.Value.IsLoaded) State.Value = new LoadState<Paged<IReadOnlyList<Shelf>>>.Failed(Loading.UserMessage(error));
        });
    }

    public void LoadMore()
    {
        if (State.Value is not LoadState<Paged<IReadOnlyList<Shelf>>>.Loaded loaded || loaded.Value.More.Askable is not { } token) return;
        State.Value = new LoadState<Paged<IReadOnlyList<Shelf>>>.Loaded(loaded.Value with { More = new MoreState.Loading(token) });
        _ = more.StartAsync(cancel => api.BrowseContinuationAsync(token, cancel),
            page => Answered(token, now => new(Merged(page.Shelves, now.Content), MoreState.Of(page.Continuation))),
            _ => Answered(token, now => now with { More = new MoreState.Failed(token) }));
    }

    private void Answered(string token, Func<Paged<IReadOnlyList<Shelf>>, Paged<IReadOnlyList<Shelf>>> change)
    {
        if (State.Value is LoadState<Paged<IReadOnlyList<Shelf>>>.Loaded { Value: var now } && now.More == new MoreState.Loading(token))
            State.Value = new LoadState<Paged<IReadOnlyList<Shelf>>>.Loaded(change(now));
    }

    /// <summary>More days after the ones shown. A day that continues ("Yesterday" again) joins the day already there.</summary>
    public static IReadOnlyList<Shelf> Merged(IReadOnlyList<Shelf> added, IReadOnlyList<Shelf> days)
    {
        var result = days.ToList();
        foreach (var shelf in added.Where(it => it.Items.Count > 0))
        {
            var index = result.FindIndex(it => it.Title == shelf.Title);
            if (index >= 0) result[index] = result[index] with { Items = [.. result[index].Items, .. shelf.Items] };
            else result.Add(shelf);
        }
        return ValueList.Of(result);
    }
}
