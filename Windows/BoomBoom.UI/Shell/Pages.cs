namespace BoomBoom.UI;

/// Which page belongs to which route.
public static class Pages
{
    public static BoomPage Make(Route route, UiContext context) => route switch
    {
        Route.Home => new HomePage(context),
        Route.Explore => new ShelvesPage(context, route, new BrowseSource.Explore(), ExploreEntries.Make(context)),
        Route.Charts => new ShelvesPage(context, route, new BrowseSource.Charts(null)),
        Route.Moods => new MoodsPage(context),
        Route.Search search => new SearchPage(context, search),
        Route.Library library => new LibraryPageView(context, library),
        Route.Downloads => new DownloadsPageView(context, route),
        // The top list is not a real playlist: it has its own page.
        Route.DownloadedCollection it when it.Id == context.Services.Listening.State.Value.TopCollectionId =>
            new TopSongsPageView(context, route),
        Route.DownloadedCollection it => new DownloadedCollectionPageView(context, it),
        Route.TopSongs => new TopSongsPageView(context, route),
        Route.History => new HistoryPageView(context, route),
        Route.Album album => new AlbumPageView(context, album),
        Route.Artist artist => new ArtistPageView(context, artist),
        Route.Playlist playlist => new PlaylistPageView(context, playlist),
        Route.Browse browse => new ShelvesPage(context, route, new BrowseSource.Endpoint(browse.Endpoint)),
        Route.Equalizer => new EqualizerPage(context),
        Route.Settings => new SettingsPageView(context, route),
        _ => throw new ArgumentOutOfRangeException(nameof(route)),
    };

    /// A page's name in the sidebar, and until the page knows a better one.
    public static string Title(Route route) => route switch
    {
        Route.Home => "Home",
        Route.Explore => "Explore",
        Route.Charts => "Charts",
        Route.Moods => "Moods & genres",
        Route.Search { Query: { } query } => query,
        Route.Search => "Search",
        Route.Library { Section: var section } => section switch
        {
            LibrarySection.Playlists => "Playlists",
            LibrarySection.Songs => "Songs",
            LibrarySection.Albums => "Albums",
            LibrarySection.Artists => "Artists",
            _ => "Subscriptions",
        },
        Route.Downloads or Route.DownloadedCollection => "Downloads",
        Route.TopSongs => ListeningStore.TopTitle,
        Route.History => "History",
        Route.Album { Known: var album } => album?.Title ?? "Album",
        Route.Artist { Known: var artist } => artist?.Name ?? "Artist",
        Route.Playlist { Known: var playlist } => playlist?.Title ?? "Playlist",
        Route.Browse { Title: var title } => title ?? "Music",
        Route.Equalizer => "Equaliser",
        _ => "Settings",
    };
}
