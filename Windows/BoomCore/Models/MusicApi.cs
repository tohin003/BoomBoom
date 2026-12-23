using System.Text.Json.Serialization;

namespace BoomBoom.Core;

/// <summary>
/// Everything the screens and the player ask YouTube Music for. Every call may throw <see cref="MusicApiException"/>;
/// calls marked "signed in" throw <see cref="MusicApiException.SignedOut"/> without an account. A cancelled call
/// throws <see cref="OperationCanceledException"/>, never a <see cref="MusicApiException"/>.
/// </summary>
public interface IMusicApi
{
    /// <summary>The same service for requests that may go out as one browser profile's account only: while another profile is
    /// active they are not sent, and throw <see cref="MusicApiException.SignedOut"/>.</summary>
    IMusicApi ForProfile(string profile) => this;

    Task<IReadOnlyList<SearchSuggestion>> SearchSuggestionsAsync(string input, CancellationToken cancel = default);
    Task<SearchResults> SearchAsync(string query, SearchFilter? filter, CancellationToken cancel = default);
    Task<SongsOrItemsContinuation> SearchContinuationAsync(string token, CancellationToken cancel = default);

    /// <summary><paramref name="chip"/> is a pill of an earlier Home page, or null for the default feed.</summary>
    Task<BrowsePage> HomeAsync(Chip? chip, CancellationToken cancel = default);
    Task<BrowsePage> ExploreAsync(CancellationToken cancel = default);
    Task<BrowsePage> ChartsAsync(string? country, CancellationToken cancel = default);
    Task<IReadOnlyList<ChipGroup>> MoodsAndGenresAsync(CancellationToken cancel = default);
    Task<BrowsePage> BrowseAsync(BrowseEndpoint endpoint, CancellationToken cancel = default);
    Task<BrowsePage> BrowseContinuationAsync(string token, CancellationToken cancel = default);

    Task<AlbumPage> AlbumAsync(string id, CancellationToken cancel = default);
    Task<ArtistPage> ArtistAsync(string id, CancellationToken cancel = default);
    Task<PlaylistPage> PlaylistAsync(string id, CancellationToken cancel = default);
    Task<SongsContinuation> PlaylistContinuationAsync(string token, CancellationToken cancel = default);

    /// <summary>With only a video id set, YouTube Music returns a radio based on the song.</summary>
    Task<WatchQueue> WatchQueueAsync(WatchEndpoint endpoint, CancellationToken cancel = default);
    Task<SongsContinuation> WatchQueueContinuationAsync(string token, CancellationToken cancel = default);
    Task<Lyrics> LyricsAsync(string browseId, CancellationToken cancel = default);
    Task<IReadOnlyList<Shelf>> RelatedAsync(string browseId, CancellationToken cancel = default);

    // The listener's library (signed in)

    Task<Account?> AccountAsync(CancellationToken cancel = default);
    Task<BrowsePage> LibraryAsync(LibrarySection section, CancellationToken cancel = default);
    Task<PlaylistPage> LikedSongsAsync(CancellationToken cancel = default);
    Task<BrowsePage> HistoryAsync(CancellationToken cancel = default);
    Task RateAsync(string videoId, LikeStatus status, CancellationToken cancel = default);
    Task RatePlaylistAsync(string id, LikeStatus status, CancellationToken cancel = default);
    Task SubscribeAsync(string channelId, bool subscribed, CancellationToken cancel = default);

    /// <summary>Sends one of an item's <see cref="LibraryTokens"/>.</summary>
    Task SendLibraryFeedbackAsync(string token, CancellationToken cancel = default);

    /// <summary>Returns the new playlist's id.</summary>
    Task<string> CreatePlaylistAsync(string title, string description, PlaylistPrivacy privacy, IReadOnlyList<string> videoIds, CancellationToken cancel = default);
    Task DeletePlaylistAsync(string id, CancellationToken cancel = default);
    Task EditPlaylistAsync(string id, string? title, string? description, PlaylistPrivacy? privacy, CancellationToken cancel = default);
    Task AddToPlaylistAsync(string id, IReadOnlyList<string> videoIds, CancellationToken cancel = default);

    /// <summary><paramref name="songs"/> need their <see cref="Song.SetVideoId"/>.</summary>
    Task RemoveFromPlaylistAsync(string id, IReadOnlyList<Song> songs, CancellationToken cancel = default);
}

/// <summary>A titled row of tiles (moods, genres).</summary>
public sealed record ChipGroup(string Title, IReadOnlyList<Chip> Chips)
{
    public IReadOnlyList<Chip> Chips { get; init => field = ValueList.Of(value); } = ValueList.Of(Chips);
    [JsonIgnore] public string Id => Title;
}

/// <summary>More rows of a list that mixes kinds (filtered search, a library tab).</summary>
public sealed record SongsOrItemsContinuation(IReadOnlyList<MusicItem> Items, string? Continuation)
{
    public IReadOnlyList<MusicItem> Items { get; init => field = ValueList.Of(value); } = ValueList.Of(Items);
}

/// <summary>What can go wrong with a call. Equal errors compare equal.</summary>
public abstract class MusicApiException : Exception
{
    private MusicApiException(string message) : base(message) { }

    /// <summary>No connection, a timeout, or a non-2xx answer. The text is for the log, not for the listener.</summary>
    public sealed class Network(string detail) : MusicApiException("network: " + detail)
    {
        public string Detail { get; } = detail;
    }

    /// <summary>YouTube Music answered, but not in a shape this client reads.</summary>
    public sealed class Unreadable(string detail) : MusicApiException("unreadable: " + detail)
    {
        public string Detail { get; } = detail;
    }

    /// <summary>The call needs an account and nobody is signed in.</summary>
    public sealed class SignedOut() : MusicApiException("signed out");

    /// <summary>YouTube Music refused (401/403): the sign-in has run out.</summary>
    public sealed class Unauthorized() : MusicApiException("unauthorized");

    public override bool Equals(object? obj) => obj is MusicApiException other && other.GetType() == GetType() && other.Message == Message;
    public override int GetHashCode() => HashCode.Combine(GetType(), Message);
}
