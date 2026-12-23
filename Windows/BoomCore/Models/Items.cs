using System.Text.Json.Serialization;

namespace BoomBoom.Core;

// The things a listener sees in YouTube Music: songs, albums, artists, playlists.

/// <summary>A named artist, with a channel (<c>UC…</c>) to open when YouTube Music links one.</summary>
public sealed record ArtistRef(string Name, string? Id = null);

/// <summary>A named album, with a browse id (<c>MPREb_…</c>) when YouTube Music links one.</summary>
public sealed record AlbumRef(string Name, string? Id = null);

[JsonConverter(typeof(JsonStringEnumConverter<LikeStatus>))]
public enum LikeStatus
{
    [JsonStringEnumMemberName("LIKE")] Like,
    [JsonStringEnumMemberName("DISLIKE")] Dislike,
    [JsonStringEnumMemberName("INDIFFERENT")] Indifferent,
}

public static class LikeStatuses
{
    public static string RawValue(this LikeStatus status) => status switch
    {
        LikeStatus.Like => "LIKE",
        LikeStatus.Dislike => "DISLIKE",
        _ => "INDIFFERENT",
    };

    public static LikeStatus? FromRawValue(string raw) => raw switch
    {
        "LIKE" => LikeStatus.Like,
        "DISLIKE" => LikeStatus.Dislike,
        "INDIFFERENT" => LikeStatus.Indifferent,
        _ => null,
    };
}

/// <summary>The tokens for "Save to library" and "Remove from library"; in the library now means Remove is the one to send.</summary>
public sealed record LibraryTokens(string? Add, string? Remove, bool IsInLibrary);

[JsonConverter(typeof(JsonStringEnumConverter<SongKind>))]
public enum SongKind
{
    /// <summary>An album track with a cover (YouTube Music's "ATV").</summary>
    [JsonStringEnumMemberName("song")] Song,

    /// <summary>A music video or an upload, with a wide still.</summary>
    [JsonStringEnumMemberName("video")] Video,

    [JsonStringEnumMemberName("episode")] Episode,
}

/// <summary>Anything that plays: a song (an album's audio), a music video, or a podcast episode.</summary>
public sealed record Song(
    string VideoId,
    string Title,
    IReadOnlyList<ArtistRef>? Artists = null,
    AlbumRef? Album = null,
    double? Duration = null,
    Artwork? Artwork = null,
    bool IsExplicit = false,
    SongKind Kind = SongKind.Song,
    string? PlaysText = null,
    LikeStatus? LikeStatus = null,
    string? SetVideoId = null,
    LibraryTokens? LibraryTokens = null,
    bool IsAvailable = true)
{
    public IReadOnlyList<ArtistRef> Artists { get; init => field = ValueList.Of(value); } = ValueList.Of(Artists);
    public Artwork Artwork { get; init; } = Artwork ?? Artwork.Empty;

    [JsonIgnore] public string Id => VideoId;

    /// <summary>"Artist A, Artist B &amp; Artist C".</summary>
    [JsonIgnore]
    public string ArtistLine => Artists.Count switch
    {
        0 => "",
        1 => Artists[0].Name,
        _ => string.Join(", ", Artists.SkipLast(1).Select(a => a.Name)) + " & " + Artists[^1].Name,
    };
}

public sealed record AlbumItem(
    string Id,
    string Title,
    string? PlaylistId = null,
    IReadOnlyList<ArtistRef>? Artists = null,
    string? Year = null,
    string? TypeText = null,
    Artwork? Artwork = null,
    bool IsExplicit = false)
{
    public IReadOnlyList<ArtistRef> Artists { get; init => field = ValueList.Of(value); } = ValueList.Of(Artists);
    public Artwork Artwork { get; init; } = Artwork ?? Artwork.Empty;
}

public sealed record ArtistItem(string Id, string Name, Artwork? Artwork = null, string? DetailText = null)
{
    public Artwork Artwork { get; init; } = Artwork ?? Artwork.Empty;
}

/// <summary><see cref="Id"/> is the playlist id without the <c>VL</c> browse prefix.</summary>
public sealed record PlaylistItem(string Id, string Title, string? DetailText = null, Artwork? Artwork = null)
{
    public Artwork Artwork { get; init; } = Artwork ?? Artwork.Empty;
}

/// <summary>One entry in a shelf, a search result or the library. The four kinds are exclusive.</summary>
[JsonPolymorphic(TypeDiscriminatorPropertyName = "type")]
[JsonDerivedType(typeof(OfSong), "song")]
[JsonDerivedType(typeof(OfAlbum), "album")]
[JsonDerivedType(typeof(OfArtist), "artist")]
[JsonDerivedType(typeof(OfPlaylist), "playlist")]
public abstract record MusicItem
{
    private MusicItem() { }

    public sealed record OfSong(Song Song) : MusicItem;
    public sealed record OfAlbum(AlbumItem Album) : MusicItem;
    public sealed record OfArtist(ArtistItem Artist) : MusicItem;
    public sealed record OfPlaylist(PlaylistItem Playlist) : MusicItem;

    [JsonIgnore] public Song? AsSong => (this as OfSong)?.Song;
    [JsonIgnore] public AlbumItem? AsAlbum => (this as OfAlbum)?.Album;
    [JsonIgnore] public ArtistItem? AsArtist => (this as OfArtist)?.Artist;
    [JsonIgnore] public PlaylistItem? AsPlaylist => (this as OfPlaylist)?.Playlist;

    [JsonIgnore]
    public string Id => this switch
    {
        OfSong s => $"song:{s.Song.VideoId}:{s.Song.SetVideoId ?? ""}",
        OfAlbum a => $"album:{a.Album.Id}",
        OfArtist a => $"artist:{a.Artist.Id}",
        _ => $"playlist:{((OfPlaylist)this).Playlist.Id}",
    };

    [JsonIgnore]
    public string Title => this switch
    {
        OfSong s => s.Song.Title,
        OfAlbum a => a.Album.Title,
        OfArtist a => a.Artist.Name,
        _ => ((OfPlaylist)this).Playlist.Title,
    };

    [JsonIgnore]
    public Artwork Artwork => this switch
    {
        OfSong s => s.Song.Artwork,
        OfAlbum a => a.Album.Artwork,
        OfArtist a => a.Artist.Artwork,
        _ => ((OfPlaylist)this).Playlist.Artwork,
    };

    /// <summary>The second line under the title, worded as YouTube Music does: "Song • Artist".</summary>
    [JsonIgnore]
    public string Subtitle => this switch
    {
        OfSong s => Dotted(s.Song.Kind switch { SongKind.Video => "Video", SongKind.Episode => "Episode", _ => "Song" }, s.Song.ArtistLine),
        OfAlbum a => Dotted(a.Album.TypeText ?? "Album", string.Join(", ", a.Album.Artists.Select(x => x.Name)), a.Album.Year ?? ""),
        OfArtist a => Dotted("Artist", a.Artist.DetailText ?? ""),
        _ => ((OfPlaylist)this).Playlist.DetailText ?? "Playlist",
    };

    private static string Dotted(params string[] parts) => string.Join(" • ", parts.Where(p => p.Length > 0));
}
