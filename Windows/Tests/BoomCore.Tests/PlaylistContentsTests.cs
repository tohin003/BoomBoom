using Xunit;

namespace BoomBoom.Core.Tests;

/// An IMusicApi that serves one playlist in pages; everything else is out of scope for these tests.
file class PagedPlaylistApi(
    PlaylistPage first, Dictionary<string, SongsContinuation>? pages = null, string? failOn = null) : IMusicApi
{
    /// Every AddToPlaylistAsync call's video ids.
    public List<IReadOnlyList<string>> Sent { get; } = [];

    public Task<PlaylistPage> PlaylistAsync(string id, CancellationToken cancel = default) => Task.FromResult(first);

    public virtual Task<SongsContinuation> PlaylistContinuationAsync(string token, CancellationToken cancel = default)
    {
        if (token == failOn) throw new MusicApiException.Network("down");
        return pages != null && pages.TryGetValue(token, out var page)
            ? Task.FromResult(page)
            : throw new MusicApiException.Unreadable("no page");
    }

    public Task AddToPlaylistAsync(string id, IReadOnlyList<string> videoIds, CancellationToken cancel = default)
    {
        Sent.Add(videoIds);
        return Task.CompletedTask;
    }

    public virtual Task<IReadOnlyList<SearchSuggestion>> SearchSuggestionsAsync(string input, CancellationToken cancel) => throw new NotSupportedException();
    public virtual Task<SearchResults> SearchAsync(string query, SearchFilter? filter, CancellationToken cancel) => throw new NotSupportedException();
    public virtual Task<SongsOrItemsContinuation> SearchContinuationAsync(string token, CancellationToken cancel) => throw new NotSupportedException();
    public virtual Task<BrowsePage> HomeAsync(Chip? chip, CancellationToken cancel) => throw new NotSupportedException();
    public virtual Task<BrowsePage> ExploreAsync(CancellationToken cancel) => throw new NotSupportedException();
    public virtual Task<BrowsePage> ChartsAsync(string? country, CancellationToken cancel) => throw new NotSupportedException();
    public virtual Task<IReadOnlyList<ChipGroup>> MoodsAndGenresAsync(CancellationToken cancel) => throw new NotSupportedException();
    public virtual Task<BrowsePage> BrowseAsync(BrowseEndpoint endpoint, CancellationToken cancel) => throw new NotSupportedException();
    public virtual Task<BrowsePage> BrowseContinuationAsync(string token, CancellationToken cancel) => throw new NotSupportedException();
    public virtual Task<AlbumPage> AlbumAsync(string id, CancellationToken cancel) => throw new NotSupportedException();
    public virtual Task<ArtistPage> ArtistAsync(string id, CancellationToken cancel) => throw new NotSupportedException();
    public virtual Task<WatchQueue> WatchQueueAsync(WatchEndpoint endpoint, CancellationToken cancel) => throw new NotSupportedException();
    public virtual Task<SongsContinuation> WatchQueueContinuationAsync(string token, CancellationToken cancel) => throw new NotSupportedException();
    public virtual Task<Lyrics> LyricsAsync(string browseId, CancellationToken cancel) => throw new NotSupportedException();
    public virtual Task<IReadOnlyList<Shelf>> RelatedAsync(string browseId, CancellationToken cancel) => throw new NotSupportedException();
    public virtual Task<Account?> AccountAsync(CancellationToken cancel) => throw new NotSupportedException();
    public virtual Task<BrowsePage> LibraryAsync(LibrarySection section, CancellationToken cancel) => throw new NotSupportedException();
    public virtual Task<PlaylistPage> LikedSongsAsync(CancellationToken cancel) => throw new NotSupportedException();
    public virtual Task<BrowsePage> HistoryAsync(CancellationToken cancel) => throw new NotSupportedException();
    public virtual Task RateAsync(string videoId, LikeStatus status, CancellationToken cancel) => throw new NotSupportedException();
    public virtual Task RatePlaylistAsync(string id, LikeStatus status, CancellationToken cancel) => throw new NotSupportedException();
    public virtual Task SubscribeAsync(string channelId, bool subscribed, CancellationToken cancel) => throw new NotSupportedException();
    public virtual Task SendLibraryFeedbackAsync(string token, CancellationToken cancel) => throw new NotSupportedException();
    public virtual Task<string> CreatePlaylistAsync(string title, string description, PlaylistPrivacy privacy, IReadOnlyList<string> videoIds, CancellationToken cancel) => throw new NotSupportedException();
    public virtual Task DeletePlaylistAsync(string id, CancellationToken cancel) => throw new NotSupportedException();
    public virtual Task EditPlaylistAsync(string id, string? title, string? description, PlaylistPrivacy? privacy, CancellationToken cancel) => throw new NotSupportedException();
    public virtual Task RemoveFromPlaylistAsync(string id, IReadOnlyList<Song> songs, CancellationToken cancel) => throw new NotSupportedException();
}

/// Every page names a new token.
file sealed class EndlessPlaylistApi(PlaylistPage first) : PagedPlaylistApi(first)
{
    public override Task<SongsContinuation> PlaylistContinuationAsync(string token, CancellationToken cancel = default)
    {
        int next = int.Parse(token[1..]) + 1;
        return Task.FromResult(new SongsContinuation([new Song($"s{next}", $"s{next}")], $"t{next}"));
    }
}

public class PlaylistContentsTests
{
    private static Song[] Songs(params string[] ids) => [.. ids.Select(id => new Song(id, id))];

    private static PlaylistPage Page(Song[] tracks, string? next = null) =>
        new(new PlaylistItem("PLx", "Mix"), Tracks: tracks, Continuation: next);

    private static Dictionary<string, SongsContinuation> Pages(params (string Token, SongsContinuation Page)[] pages) =>
        pages.ToDictionary(p => p.Token, p => p.Page);

    [Fact]
    public async Task OnePage()
    {
        var api = new PagedPlaylistApi(Page(Songs("a", "b")));
        Assert.Equal(["a", "b"], (await api.VideoIdsInPlaylistAsync("PLx")).Order());
    }

    [Fact]
    public async Task SeveralPages()
    {
        var api = new PagedPlaylistApi(Page(Songs("a"), "t1"),
            Pages(("t1", new(Songs("b"), "t2")), ("t2", new(Songs("c", "a"), null))));
        Assert.Equal(["a", "b", "c"], (await api.VideoIdsInPlaylistAsync("PLx")).Order());
    }

    [Fact]
    public async Task LoopingContinuationThrows()
    {
        var api = new PagedPlaylistApi(Page(Songs("a"), "t1"),
            Pages(("t1", new(Songs("b"), "t2")), ("t2", new(Songs("c"), "t1"))));
        await Assert.ThrowsAnyAsync<MusicApiException>(() => api.VideoIdsInPlaylistAsync("PLx"));
    }

    [Fact]
    public async Task EndlessContinuationThrows()
    {
        // The 1000-page bound stops it.
        var api = new EndlessPlaylistApi(Page(Songs("a"), "t0"));
        await Assert.ThrowsAsync<MusicApiException.Unreadable>(() => api.VideoIdsInPlaylistAsync("PLx"));
    }

    [Fact]
    public async Task FailedPageThrows()
    {
        var api = new PagedPlaylistApi(Page(Songs("a"), "t1"), failOn: "t1");
        await Assert.ThrowsAnyAsync<MusicApiException>(() => api.VideoIdsInPlaylistAsync("PLx"));
    }

    [Fact]
    public async Task SavingSongsAllInThePlaylistSendsNothing()
    {
        var api = new PagedPlaylistApi(Page(Songs("a"), "t1"), Pages(("t1", new(Songs("b"), null))));
        Assert.Empty(await api.AddMissingAsync(["a", "b", "a"], "PLx"));
        Assert.Empty(api.Sent);
    }

    [Fact]
    public async Task SavingSendsOnlyTheMissingSongsEachOnce()
    {
        var api = new PagedPlaylistApi(Page(Songs("a"), "t1"), Pages(("t1", new(Songs("c"), null))));
        Assert.Equal(["b", "d"], await api.AddMissingAsync(["a", "b", "b", "c", "d"], "PLx"));
        Assert.Equal(["b", "d"], Assert.Single(api.Sent));
    }

    [Fact]
    public async Task SavingToAPlaylistThatCannotBeReadSendsNothing()
    {
        var api = new PagedPlaylistApi(Page(Songs("a"), "t1"), failOn: "t1");
        await Assert.ThrowsAnyAsync<MusicApiException>(() => api.AddMissingAsync(["b"], "PLx"));
        Assert.Empty(api.Sent);
    }
}
