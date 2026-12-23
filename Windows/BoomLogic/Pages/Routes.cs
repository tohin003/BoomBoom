using BoomBoom.Core;

namespace BoomBoom.Logic.Pages;

/// <summary>A page of the window. `Known` is what the clicked card already showed, for the page's first moment.</summary>
public abstract record Route
{
    private Route() { }

    public sealed record Home : Route;
    public sealed record Explore : Route;
    public sealed record Charts : Route;
    public sealed record Moods : Route;
    public sealed record Search(string? Query = null) : Route;
    public sealed record Library(LibrarySection Section) : Route;
    public sealed record Downloads : Route;
    public sealed record DownloadedCollection(string Id) : Route;
    public sealed record TopSongs : Route;
    public sealed record History : Route;
    public sealed record Album(string Id, AlbumItem? Known = null) : Route;
    public sealed record Artist(string Id, ArtistItem? Known = null) : Route;
    public sealed record Playlist(string Id, PlaylistItem? Known = null) : Route;
    public sealed record Browse(BrowseEndpoint Endpoint, string? Title = null) : Route;
    public sealed record Equalizer : Route;
    public sealed record Settings : Route;

    /// <summary>The kind of page: the end of its AutomationId, and what `--page` takes.</summary>
    public string Name => this switch
    {
        Home => "home",
        Explore => "explore",
        Charts => "charts",
        Moods => "moods",
        Search => "search",
        Library library => library.Section.RawValue(),
        Downloads => "downloads",
        DownloadedCollection => "downloaded",
        TopSongs => "top",
        History => "history",
        Album => "album",
        Artist => "artist",
        Playlist => "playlist",
        Browse => "browse",
        Equalizer => "equalizer",
        _ => "settings",
    };

    /// <summary>Which page it is. Two routes with one key show the same thing, whatever each knew beforehand.</summary>
    public string Key => this switch
    {
        DownloadedCollection it => "downloaded:" + it.Id,
        Album it => "album:" + it.Id,
        Artist it => "artist:" + it.Id,
        Playlist it => "playlist:" + PlaylistIndex.Plain(it.Id),
        Browse it => $"browse:{it.Endpoint.BrowseId}:{it.Endpoint.Params}",
        _ => Name,
    };

    /// <summary>A page the sidebar opens. It keeps its content and place while others are looked at.</summary>
    public bool IsSection =>
        this is Home or Explore or Search or Library or Downloads or TopSongs or History or Settings;

    /// <summary>What Ctrl+1 to Ctrl+9 open, in the sidebar's order.</summary>
    public static IReadOnlyList<Route> Numbered { get; } =
    [
        new Home(), new Explore(), .. Enum.GetValues<LibrarySection>().Select(it => new Library(it)), new Downloads(), new TopSongs(),
    ];

    public static Route Of(BrowseEndpoint endpoint, string? title = null) => endpoint switch
    {
        { PageType: PageType.Album } => new Album(endpoint.BrowseId),
        { PageType: PageType.Artist or PageType.UserChannel } => new Artist(endpoint.BrowseId),
        { PageType: PageType.Playlist } => new Playlist(endpoint.BrowseId),
        _ => new Browse(endpoint, title),
    };

    /// <summary>The page behind a card or a row. Songs have none: they play.</summary>
    public static Route? Of(MusicItem item) => item switch
    {
        MusicItem.OfAlbum it => new Album(it.Album.Id, it.Album),
        MusicItem.OfArtist it => new Artist(it.Artist.Id, it.Artist),
        MusicItem.OfPlaylist it => new Playlist(it.Playlist.Id, it.Playlist),
        _ => null,
    };

    /// <summary>`--page`: a page's name, with ":" and an id or the words to search for where it needs one. Null: no such page.</summary>
    public static Route? Parse(string? text)
    {
        var parts = (text ?? "").Split(':', 2);
        var rest = parts.Length == 2 && parts[1].Length > 0 ? parts[1] : null;
        return parts[0] switch
        {
            "home" => new Home(),
            "explore" => new Explore(),
            "charts" => new Charts(),
            "moods" => new Moods(),
            "search" => new Search(rest),
            "downloads" => new Downloads(),
            "downloaded" when rest is not null => new DownloadedCollection(rest),
            "top" => new TopSongs(),
            "history" => new History(),
            "album" when rest is not null => new Album(rest),
            "artist" when rest is not null => new Artist(rest),
            "playlist" when rest is not null => new Playlist(rest),
            "browse" when rest is not null => new Browse(new BrowseEndpoint(rest)),
            "equalizer" => new Equalizer(),
            "settings" => new Settings(),
            "library" => new Library(LibrarySection.Playlists),
            var name when Enum.GetValues<LibrarySection>().Where(it => it.RawValue() == name).ToList() is [var section] => new Library(section),
            _ => null,
        };
    }
}

public enum SidePanel { UpNext, Lyrics, Related }

/// <summary>What a page asks of the window.</summary>
public interface INavigator
{
    void Open(Route route);
    void Back();
    bool CanGoBack { get; }
    /// <summary>The page on top is loaded afresh.</summary>
    void Reload();
    /// <param name="title">What the link was called, shown until the page knows its own.</param>
    void OpenEndpoint(BrowseEndpoint endpoint, string? title = null);
    /// <summary>Plays a song, opens the rest.</summary>
    void OpenItem(MusicItem item);
    void OpenNowPlaying();
    void CloseNowPlaying();
    /// <summary>Null closes the panel.</summary>
    void ShowPanel(SidePanel? panel);
    void OpenEqualizer();
    void SignIn();
    void SaveToPlaylist(IReadOnlyList<Song> songs);
    /// <summary>A short note over the page, which goes away by itself.</summary>
    void Notify(string message);
}

/// <summary>Where the listener has been: the page shown and the ones Back leads to. Never empty.</summary>
public sealed class PageHistory(Route start)
{
    private const int Most = 100;
    private readonly List<Route> entries = [start];

    public Route Current => entries[^1];
    public bool CanGoBack => entries.Count > 1;

    /// <summary>The sidebar's row for the page shown: its own, or the one of the section it was opened from.</summary>
    public Route? Section => entries.LastOrDefault(it => it.IsSection);

    /// <summary>False when the page is already shown: a link clicked twice opens once.</summary>
    public bool Open(Route route)
    {
        if (route.Key == Current.Key && route is not Route.Search) return false;
        // Another search takes the place of the one shown: Back leads to where the searching began.
        if (route is Route.Search && Current is Route.Search) entries.RemoveAt(entries.Count - 1);
        entries.Add(route);
        if (entries.Count > Most) entries.RemoveAt(0);
        return true;
    }

    public bool Back()
    {
        if (!CanGoBack) return false;
        entries.RemoveAt(entries.Count - 1);
        return true;
    }
}
