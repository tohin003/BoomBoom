using System.Text.Json.Serialization;

namespace BoomBoom.Core;

// Pages and their parts: what a screen draws after one request.

[JsonConverter(typeof(JsonStringEnumConverter<PageType>))]
public enum PageType
{
    [JsonStringEnumMemberName("album")] Album,
    [JsonStringEnumMemberName("artist")] Artist,
    [JsonStringEnumMemberName("playlist")] Playlist,
    [JsonStringEnumMemberName("userChannel")] UserChannel,
    [JsonStringEnumMemberName("podcast")] Podcast,
    [JsonStringEnumMemberName("generic")] Generic,
}

/// <summary>Where a "More" button, a chip or a card leads: a <c>browse</c> request with YouTube Music's own id.</summary>
public sealed record BrowseEndpoint(string BrowseId, string? Params = null, PageType PageType = PageType.Generic);

/// <summary>What a play button starts: a <c>next</c> request.</summary>
public sealed record WatchEndpoint(string? VideoId = null, string? PlaylistId = null, string? Params = null, int? Index = null);

/// <summary>A filter pill on Home, or a mood or genre tile in Explore (<see cref="ColorHex"/> is 0xRRGGBB).</summary>
public sealed record Chip(string Title, BrowseEndpoint? Endpoint, bool IsSelected = false, int? ColorHex = null)
{
    [JsonIgnore] public string Id => Title + (Endpoint?.Params ?? "");
}

[JsonConverter(typeof(JsonStringEnumConverter<SearchFilter>))]
public enum SearchFilter
{
    [JsonStringEnumMemberName("songs")] Songs,
    [JsonStringEnumMemberName("videos")] Videos,
    [JsonStringEnumMemberName("albums")] Albums,
    [JsonStringEnumMemberName("artists")] Artists,
    [JsonStringEnumMemberName("communityPlaylists")] CommunityPlaylists,
    [JsonStringEnumMemberName("featuredPlaylists")] FeaturedPlaylists,
    [JsonStringEnumMemberName("podcasts")] Podcasts,
    [JsonStringEnumMemberName("episodes")] Episodes,
    [JsonStringEnumMemberName("profiles")] Profiles,
}

public static class SearchFilters
{
    public static string RawValue(this SearchFilter filter) => filter switch
    {
        SearchFilter.Songs => "songs",
        SearchFilter.Videos => "videos",
        SearchFilter.Albums => "albums",
        SearchFilter.Artists => "artists",
        SearchFilter.CommunityPlaylists => "communityPlaylists",
        SearchFilter.FeaturedPlaylists => "featuredPlaylists",
        SearchFilter.Podcasts => "podcasts",
        SearchFilter.Episodes => "episodes",
        _ => "profiles",
    };

    public static string Title(this SearchFilter filter) => filter switch
    {
        SearchFilter.Songs => "Songs",
        SearchFilter.Videos => "Videos",
        SearchFilter.Albums => "Albums",
        SearchFilter.Artists => "Artists",
        SearchFilter.CommunityPlaylists => "Community playlists",
        SearchFilter.FeaturedPlaylists => "Featured playlists",
        SearchFilter.Podcasts => "Podcasts",
        SearchFilter.Episodes => "Episodes",
        _ => "Profiles",
    };
}

[JsonConverter(typeof(JsonStringEnumConverter<ShelfLayout>))]
public enum ShelfLayout
{
    /// <summary>Side-scrolling cards.</summary>
    [JsonStringEnumMemberName("carousel")] Carousel,

    /// <summary>Rows: small cover, title, second line.</summary>
    [JsonStringEnumMemberName("list")] List,

    /// <summary>Rows in side-scrolling columns of four ("Quick picks").</summary>
    [JsonStringEnumMemberName("columns")] Columns,

    [JsonStringEnumMemberName("grid")] Grid,

    /// <summary>The big "Top result" card: the top item first, then its quick rows.</summary>
    [JsonStringEnumMemberName("topResult")] TopResult,

    /// <summary>Numbered rows with a trend arrow (charts).</summary>
    [JsonStringEnumMemberName("ranked")] Ranked,

    /// <summary>A block of text, held in <see cref="Shelf.Text"/>.</summary>
    [JsonStringEnumMemberName("text")] Text,
}

/// <summary>A titled group of items: a carousel on Home, a section of search results, an artist's albums.</summary>
public sealed record Shelf(
    string Id,
    string Title,
    ShelfLayout Layout,
    string? Strapline = null,
    Artwork? HeaderArtwork = null,
    IReadOnlyList<MusicItem>? Items = null,
    BrowseEndpoint? More = null,
    SearchFilter? MoreFilter = null,
    string? Text = null,
    string? Continuation = null)
{
    public IReadOnlyList<MusicItem> Items { get; init => field = ValueList.Of(value); } = ValueList.Of(Items);
}

/// <summary>A page of shelves: Home, Explore, charts, a mood, a "More" page, a library tab.</summary>
public sealed record BrowsePage(
    string? Title = null,
    IReadOnlyList<Chip>? Chips = null,
    IReadOnlyList<Shelf>? Shelves = null,
    string? Continuation = null)
{
    public IReadOnlyList<Chip> Chips { get; init => field = ValueList.Of(value); } = ValueList.Of(Chips);
    public IReadOnlyList<Shelf> Shelves { get; init => field = ValueList.Of(value); } = ValueList.Of(Shelves);
}

/// <summary>One line under the search field while typing.</summary>
[JsonPolymorphic(TypeDiscriminatorPropertyName = "type")]
[JsonDerivedType(typeof(Query), "query")]
[JsonDerivedType(typeof(Item), "item")]
public abstract record SearchSuggestion
{
    private SearchSuggestion() { }

    /// <summary>Words to search for.</summary>
    public sealed record Query(SuggestedQuery Suggestion) : SearchSuggestion
    {
        [JsonPropertyName("query")] public SuggestedQuery Suggestion { get; init; } = Suggestion;
    }

    /// <summary>A song, artist, album or playlist to open at once.</summary>
    public sealed record Item(MusicItem Music) : SearchSuggestion
    {
        [JsonPropertyName("item")] public MusicItem Music { get; init; } = Music;
    }

    [JsonIgnore] public string Id => this is Query q ? $"q:{q.Suggestion.Text}" : $"i:{((Item)this).Music.Id}";
}

/// <summary><see cref="Runs"/> is never empty: a suggestion without styling is one plain run of its whole text.</summary>
public sealed record SuggestedQuery(string Text, IReadOnlyList<SuggestedQuery.Run>? Runs = null, bool IsFromHistory = false)
{
    public sealed record Run(string Text, bool IsBold);

    public IReadOnlyList<Run> Runs { get; init => field = NonEmpty(value); } = NonEmpty(Runs ?? [new Run(Text, false)]);

    private static ValueList<Run> NonEmpty(IReadOnlyList<Run> runs) => runs.Count > 0
        ? ValueList.Of(runs)
        : throw new ArgumentException("a suggestion has at least one run; use SuggestedQuery.Of for styling that may be missing");

    /// <summary>Like the constructor, but empty <paramref name="runs"/> means "the whole text, not bold".</summary>
    public static SuggestedQuery Of(string text, IReadOnlyList<Run> runs, bool isFromHistory = false) =>
        new(text, runs.Count == 0 ? null : runs, isFromHistory);
}

/// <summary>Unfiltered: a TopResult shelf, then one List shelf per kind. Filtered: one List shelf.</summary>
public sealed record SearchResults(
    string Query,
    string? CorrectedQuery = null,
    SearchFilter? Filter = null,
    IReadOnlyList<Shelf>? Shelves = null,
    string? Continuation = null)
{
    public IReadOnlyList<Shelf> Shelves { get; init => field = ValueList.Of(value); } = ValueList.Of(Shelves);
}

public sealed record AlbumPage(
    AlbumItem Album,
    string? Description = null,
    string? StatsText = null,
    IReadOnlyList<Song>? Tracks = null,
    IReadOnlyList<Shelf>? Shelves = null,
    LikeStatus? LikeStatus = null,
    LibraryTokens? LibraryTokens = null)
{
    public IReadOnlyList<Song> Tracks { get; init => field = ValueList.Of(value); } = ValueList.Of(Tracks);
    public IReadOnlyList<Shelf> Shelves { get; init => field = ValueList.Of(value); } = ValueList.Of(Shelves);
}

public sealed record ArtistPage(
    ArtistItem Artist,
    Artwork? Banner = null,
    string? Description = null,
    string? SubscribersText = null,
    string? MonthlyListenersText = null,
    bool IsSubscribed = false,
    WatchEndpoint? Shuffle = null,
    WatchEndpoint? Radio = null,
    IReadOnlyList<Shelf>? Shelves = null)
{
    public Artwork Banner { get; init; } = Banner ?? Artwork.Empty;
    public IReadOnlyList<Shelf> Shelves { get; init => field = ValueList.Of(value); } = ValueList.Of(Shelves);
}

public sealed record PlaylistPage(
    PlaylistItem Playlist,
    string? Description = null,
    string? AuthorName = null,
    Artwork? AuthorArtwork = null,
    string? StatsText = null,
    IReadOnlyList<Song>? Tracks = null,
    string? Continuation = null,
    bool IsEditable = false,
    LikeStatus? LikeStatus = null,
    IReadOnlyList<Shelf>? Shelves = null)
{
    public IReadOnlyList<Song> Tracks { get; init => field = ValueList.Of(value); } = ValueList.Of(Tracks);
    public IReadOnlyList<Shelf> Shelves { get; init => field = ValueList.Of(value); } = ValueList.Of(Shelves);
}

/// <summary>More rows for a list that scrolls on (playlist tracks, filtered search, a queue).</summary>
public sealed record SongsContinuation(IReadOnlyList<Song> Songs, string? Continuation)
{
    public IReadOnlyList<Song> Songs { get; init => field = ValueList.Of(value); } = ValueList.Of(Songs);
}

/// <summary>The "Up next" queue YouTube Music builds for a song.</summary>
public sealed record WatchQueue(
    IReadOnlyList<Song>? Songs = null,
    int CurrentIndex = 0,
    string? PlaylistId = null,
    string? Continuation = null,
    string? LyricsBrowseId = null,
    string? RelatedBrowseId = null)
{
    public IReadOnlyList<Song> Songs { get; init => field = ValueList.Of(value); } = ValueList.Of(Songs);
}

public sealed record Lyrics(IReadOnlyList<Lyrics.Line> Lines, string? Source = null)
{
    /// <summary><see cref="Start"/> is seconds from the start, when the lyrics are timed.</summary>
    public sealed record Line(string Text, double? Start = null);

    public IReadOnlyList<Line> Lines { get; init => field = ValueList.Of(value); } = ValueList.Of(Lines);

    [JsonIgnore] public bool IsTimed => Lines.Any(l => l.Start is not null);
}

/// <summary>The signed-in listener. <see cref="IsPremium"/>: 256 kbps audio.</summary>
public sealed record Account(string Name, string? Handle = null, Artwork? Artwork = null, bool IsPremium = false)
{
    public Artwork Artwork { get; init; } = Artwork ?? Artwork.Empty;
}

[JsonConverter(typeof(JsonStringEnumConverter<PlaylistPrivacy>))]
public enum PlaylistPrivacy
{
    [JsonStringEnumMemberName("PUBLIC")] Public,
    [JsonStringEnumMemberName("UNLISTED")] Unlisted,
    [JsonStringEnumMemberName("PRIVATE")] Private,
}

/// <summary>The lists under Library.</summary>
[JsonConverter(typeof(JsonStringEnumConverter<LibrarySection>))]
public enum LibrarySection
{
    [JsonStringEnumMemberName("playlists")] Playlists,
    [JsonStringEnumMemberName("songs")] Songs,
    [JsonStringEnumMemberName("albums")] Albums,
    [JsonStringEnumMemberName("artists")] Artists,
    [JsonStringEnumMemberName("subscriptions")] Subscriptions,
}

public static class LibraryEnums
{
    public static string RawValue(this PlaylistPrivacy privacy) => privacy switch
    {
        PlaylistPrivacy.Public => "PUBLIC",
        PlaylistPrivacy.Unlisted => "UNLISTED",
        _ => "PRIVATE",
    };

    public static string RawValue(this LibrarySection section) => section switch
    {
        LibrarySection.Playlists => "playlists",
        LibrarySection.Songs => "songs",
        LibrarySection.Albums => "albums",
        LibrarySection.Artists => "artists",
        _ => "subscriptions",
    };

    public static string Title(this LibrarySection section) => section switch
    {
        LibrarySection.Playlists => "Playlists",
        LibrarySection.Songs => "Songs",
        LibrarySection.Albums => "Albums",
        LibrarySection.Artists => "Artists",
        _ => "Subscriptions",
    };
}
