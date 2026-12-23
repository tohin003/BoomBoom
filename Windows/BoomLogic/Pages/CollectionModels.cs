using BoomBoom.Core;

namespace BoomBoom.Logic.Pages;

// The album, artist and playlist pages' state. Each page loads once and again on Retry or a refresh, which keeps the
// page on screen until the new one arrives. Save and Subscribe are OptimisticToggles: shown at once, sent one request
// at a time, and finished even if the page is left meanwhile.

/// <summary>Sends a toggle's wishes one at a time through <c>send</c>; a refused one is said in a note.</summary>
internal sealed class ToggleSender(Observable<OptimisticToggle> toggle, Func<bool, Task> send, Action<string> notify)
{
    public void Tap()
    {
        var (next, value) = toggle.Value.Flip();
        toggle.Value = next;
        if (value is { } wish) _ = DispatchAsync(wish);
    }

    private async Task DispatchAsync(bool value)
    {
        var succeeded = true;
        try
        {
            await send(value);
        }
        catch (Exception error)
        {
            succeeded = false;
            notify("Couldn't save that change. " + Loading.UserMessage(error));
        }
        var (next, again) = toggle.Value.Answered(succeeded);
        toggle.Value = next;
        if (again is { } wish) await DispatchAsync(wish);
    }
}

public sealed class AlbumModel
{
    private readonly string id;
    private readonly IMusicApi api;
    private readonly RequestSlot request = new();
    private readonly ToggleSender sender;

    public AlbumModel(string id, IMusicApi api, Action<string> notify)
    {
        (this.id, this.api) = (id, api);
        sender = new(Library, adding => api.SendLibraryFeedbackAsync(Token(adding) ?? throw new MusicApiException.Unreadable("no token")), notify);
    }

    public Observable<LoadState<AlbumPage>> State { get; } = new(new LoadState<AlbumPage>.Loading());
    /// <summary>In the listener's library.</summary>
    public Observable<OptimisticToggle> Library { get; } = new(new OptimisticToggle(false));

    private AlbumPage? Page => (State.Value as LoadState<AlbumPage>.Loaded)?.Value;

    public void LoadIfNeeded()
    {
        if (!State.Value.IsLoaded && !request.IsBusy) _ = LoadAsync();
    }

    public void Retry() => _ = LoadAsync();

    public Task LoadAsync()
    {
        if (!State.Value.IsLoaded) State.Value = new LoadState<AlbumPage>.Loading();
        return request.StartAsync(cancel => api.AlbumAsync(id, cancel), page =>
        {
            State.Value = new LoadState<AlbumPage>.Loaded(page);
            Library.Value = Library.Value.Reload(page.LibraryTokens?.IsInLibrary ?? false);
        }, error =>
        {
            if (!State.Value.IsLoaded) State.Value = new LoadState<AlbumPage>.Failed(Loading.UserMessage(error));
        });
    }

    /// <summary>False for an album the service gives no token for that change.</summary>
    public bool CanToggle => Token(!Library.Value.IsOn) is not null;

    public void ToggleLibrary()
    {
        if (CanToggle) sender.Tap();
    }

    private string? Token(bool adding) => adding ? Page?.LibraryTokens?.Add : Page?.LibraryTokens?.Remove;
}

public sealed class ArtistModel
{
    private readonly string id;
    private readonly IMusicApi api;
    private readonly RequestSlot request = new();
    private readonly ToggleSender sender;

    public ArtistModel(string id, IMusicApi api, Action<string> notify)
    {
        (this.id, this.api) = (id, api);
        sender = new(Subscription, on => api.SubscribeAsync(Page?.Artist.Id ?? id, on), notify);
    }

    public Observable<LoadState<ArtistPage>> State { get; } = new(new LoadState<ArtistPage>.Loading());
    public Observable<OptimisticToggle> Subscription { get; } = new(new OptimisticToggle(false));

    private ArtistPage? Page => (State.Value as LoadState<ArtistPage>.Loaded)?.Value;

    public void LoadIfNeeded()
    {
        if (!State.Value.IsLoaded && !request.IsBusy) _ = LoadAsync();
    }

    public void Retry() => _ = LoadAsync();

    public Task LoadAsync()
    {
        if (!State.Value.IsLoaded) State.Value = new LoadState<ArtistPage>.Loading();
        return request.StartAsync(cancel => api.ArtistAsync(id, cancel), page =>
        {
            State.Value = new LoadState<ArtistPage>.Loaded(page);
            Subscription.Value = Subscription.Value.Reload(page.IsSubscribed);
        }, error =>
        {
            if (!State.Value.IsLoaded) State.Value = new LoadState<ArtistPage>.Failed(Loading.UserMessage(error));
        });
    }

    public void ToggleSubscription()
    {
        if (Page is not null) sender.Tap();
    }
}

public sealed class PlaylistModel
{
    private readonly string id;
    private readonly IMusicApi api;
    private readonly RequestSlot request = new();
    /// <summary>The next songs; dropped whenever the page is replaced.</summary>
    private readonly RequestSlot more = new();
    private readonly ToggleSender sender;

    public PlaylistModel(string id, IMusicApi api, Action<string> notify)
    {
        (this.id, this.api) = (id, api);
        sender = new(Saved, saving => api.RatePlaylistAsync(Page?.Content.Playlist.Id ?? id,
            saving ? LikeStatus.Like : LikeStatus.Indifferent), notify);
    }

    /// <summary>The page, its songs so far (<c>Content.Tracks</c>) and the next part of them.</summary>
    public Observable<LoadState<Paged<PlaylistPage>>> State { get; } = new(new LoadState<Paged<PlaylistPage>>.Loading());
    /// <summary>Saved to the library (liked).</summary>
    public Observable<OptimisticToggle> Saved { get; } = new(new OptimisticToggle(false));

    private Paged<PlaylistPage>? Page => (State.Value as LoadState<Paged<PlaylistPage>>.Loaded)?.Value;

    public void LoadIfNeeded()
    {
        if (!State.Value.IsLoaded && !request.IsBusy) _ = LoadAsync();
    }

    public void Retry() => _ = LoadAsync();

    /// <summary>Songs keep loading as the listener scrolls until the new page arrives.</summary>
    public Task LoadAsync()
    {
        if (!State.Value.IsLoaded) Show(new LoadState<Paged<PlaylistPage>>.Loading());
        return request.StartAsync(cancel => api.PlaylistAsync(id, cancel), page =>
        {
            Show(new LoadState<Paged<PlaylistPage>>.Loaded(new(page, MoreState.Of(page.Continuation))));
            Saved.Value = Saved.Value.Reload(page.LikeStatus == LikeStatus.Like);
        }, error =>
        {
            if (!State.Value.IsLoaded) Show(new LoadState<Paged<PlaylistPage>>.Failed(Loading.UserMessage(error)));
        });
    }

    /// <summary>The only place the page is replaced. A load-more for the old songs goes with them.</summary>
    private void Show(LoadState<Paged<PlaylistPage>> next)
    {
        more.Cancel();
        State.Value = next;
    }

    public void LoadMore()
    {
        if (Page is not { } list || list.More.Askable is not { } token) return;
        State.Value = new LoadState<Paged<PlaylistPage>>.Loaded(list with { More = new MoreState.Loading(token) });
        _ = more.StartAsync(cancel => api.PlaylistContinuationAsync(token, cancel),
            next => Answered(token, now => new(now.Content with
            {
                Tracks = [.. now.Content.Tracks, .. next.Songs], Continuation = next.Continuation,
            }, MoreState.Of(next.Continuation))),
            _ => Answered(token, now => now with { More = new MoreState.Failed(token) }));
    }

    private void Answered(string token, Func<Paged<PlaylistPage>, Paged<PlaylistPage>> change)
    {
        if (Page is { } now && now.More == new MoreState.Loading(token))
            State.Value = new LoadState<Paged<PlaylistPage>>.Loaded(change(now));
    }

    public void ToggleSaved()
    {
        if (State.Value.IsLoaded) sender.Tap();
    }
}
