using BoomBoom.Core;

namespace BoomBoom.Logic.Tests;

/// <summary>A data source that answers every call with nothing; tests override the calls they care about.</summary>
public class FakeMusicApi : IMusicApi
{
    /// <summary>Songs v0, v1, … of 100 seconds each.</summary>
    public static IReadOnlyList<Song> Songs(int count) =>
        [.. Enumerable.Range(0, count).Select(i => new Song($"v{i}", $"Track {i}", Duration: 100))];

    public virtual Task<IReadOnlyList<SearchSuggestion>> SearchSuggestionsAsync(string input, CancellationToken cancel = default) => Task.FromResult<IReadOnlyList<SearchSuggestion>>([]);
    public virtual Task<SearchResults> SearchAsync(string query, SearchFilter? filter, CancellationToken cancel = default) => Task.FromResult(new SearchResults(query));
    public virtual Task<SongsOrItemsContinuation> SearchContinuationAsync(string token, CancellationToken cancel = default) => Task.FromResult(new SongsOrItemsContinuation([], null));
    public virtual Task<BrowsePage> HomeAsync(Chip? chip, CancellationToken cancel = default) => Task.FromResult(new BrowsePage());
    public virtual Task<BrowsePage> ExploreAsync(CancellationToken cancel = default) => Task.FromResult(new BrowsePage());
    public virtual Task<BrowsePage> ChartsAsync(string? country, CancellationToken cancel = default) => Task.FromResult(new BrowsePage());
    public virtual Task<IReadOnlyList<ChipGroup>> MoodsAndGenresAsync(CancellationToken cancel = default) => Task.FromResult<IReadOnlyList<ChipGroup>>([]);
    public virtual Task<BrowsePage> BrowseAsync(BrowseEndpoint endpoint, CancellationToken cancel = default) => Task.FromResult(new BrowsePage());
    public virtual Task<BrowsePage> BrowseContinuationAsync(string token, CancellationToken cancel = default) => Task.FromResult(new BrowsePage());
    public virtual Task<AlbumPage> AlbumAsync(string id, CancellationToken cancel = default) => Task.FromResult(new AlbumPage(new AlbumItem(id, id)));
    public virtual Task<ArtistPage> ArtistAsync(string id, CancellationToken cancel = default) => Task.FromResult(new ArtistPage(new ArtistItem(id, id)));
    public virtual Task<PlaylistPage> PlaylistAsync(string id, CancellationToken cancel = default) => Task.FromResult(new PlaylistPage(new PlaylistItem(id, id)));
    public virtual Task<SongsContinuation> PlaylistContinuationAsync(string token, CancellationToken cancel = default) => Task.FromResult(new SongsContinuation([], null));
    public virtual Task<WatchQueue> WatchQueueAsync(WatchEndpoint endpoint, CancellationToken cancel = default) => Task.FromResult(new WatchQueue());
    public virtual Task<SongsContinuation> WatchQueueContinuationAsync(string token, CancellationToken cancel = default) => Task.FromResult(new SongsContinuation([], null));
    public virtual Task<Lyrics> LyricsAsync(string browseId, CancellationToken cancel = default) => Task.FromResult(new Lyrics([]));
    public virtual Task<IReadOnlyList<Shelf>> RelatedAsync(string browseId, CancellationToken cancel = default) => Task.FromResult<IReadOnlyList<Shelf>>([]);
    public virtual Task<Account?> AccountAsync(CancellationToken cancel = default) => Task.FromResult<Account?>(null);
    public virtual Task<BrowsePage> LibraryAsync(LibrarySection section, CancellationToken cancel = default) => Task.FromResult(new BrowsePage());
    public virtual Task<PlaylistPage> LikedSongsAsync(CancellationToken cancel = default) => Task.FromResult(new PlaylistPage(new PlaylistItem("LM", "Liked")));
    public virtual Task<BrowsePage> HistoryAsync(CancellationToken cancel = default) => Task.FromResult(new BrowsePage());
    public virtual Task RateAsync(string videoId, LikeStatus status, CancellationToken cancel = default) => Task.CompletedTask;
    public virtual Task RatePlaylistAsync(string id, LikeStatus status, CancellationToken cancel = default) => Task.CompletedTask;
    public virtual Task SubscribeAsync(string channelId, bool subscribed, CancellationToken cancel = default) => Task.CompletedTask;
    public virtual Task SendLibraryFeedbackAsync(string token, CancellationToken cancel = default) => Task.CompletedTask;
    public virtual Task<string> CreatePlaylistAsync(string title, string description, PlaylistPrivacy privacy, IReadOnlyList<string> videoIds, CancellationToken cancel = default) => Task.FromResult("PL");
    public virtual Task DeletePlaylistAsync(string id, CancellationToken cancel = default) => Task.CompletedTask;
    public virtual Task EditPlaylistAsync(string id, string? title, string? description, PlaylistPrivacy? privacy, CancellationToken cancel = default) => Task.CompletedTask;
    public virtual Task AddToPlaylistAsync(string id, IReadOnlyList<string> videoIds, CancellationToken cancel = default) => Task.CompletedTask;
    public virtual Task RemoveFromPlaylistAsync(string id, IReadOnlyList<Song> songs, CancellationToken cancel = default) => Task.CompletedTask;
}
