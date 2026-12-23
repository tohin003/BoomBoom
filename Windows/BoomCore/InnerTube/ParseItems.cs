using System.Text.Json;

namespace BoomBoom.Core;

// One entry of a list or carousel as a MusicItem. Unknown or incomplete renderers give null and are skipped.
internal static partial class Parse
{
    /// The " • " run put between two columns read as one line.
    private static readonly JsonElement DotRun = Json.Parse("""{"text":" • "}""");

    /// Any item renderer wrapper ({"musicResponsiveListItemRenderer": {...}} and friends).
    public static MusicItem? Item(JsonElement wrapper)
    {
        if (wrapper.SoleEntry() is not var (key, renderer)) return null;
        return key switch
        {
            "musicResponsiveListItemRenderer" => ResponsiveItem(renderer),
            "musicTwoRowItemRenderer" => TwoRowItem(renderer),
            "musicMultiRowListItemRenderer" => SongItem(MultiRowItem(renderer)),
            "playlistPanelVideoRenderer" => SongItem(PanelSong(renderer)),
            "playlistPanelVideoWrapperRenderer" => SongItem(PanelSong(renderer.At("primaryRenderer", "playlistPanelVideoRenderer"))),
            _ => null,
        };
    }

    private static MusicItem? SongItem(Song? song) => song == null ? null : new MusicItem.OfSong(song);

    // List rows

    public static IReadOnlyList<JsonElement> FlexColumns(JsonElement renderer) =>
        renderer.At("flexColumns").Array().Select(column => column.At("musicResponsiveListItemFlexColumnRenderer", "text")).ToList();

    /// A row with a small cover and columns of text: search results, album tracks, playlist entries, charts.
    /// typeWordFirst is for unfiltered search rows, whose second line always starts with the kind ("Song • …").
    public static MusicItem? ResponsiveItem(JsonElement renderer, bool typeWordFirst = false)
    {
        var columns = FlexColumns(renderer);
        if (columns.Count == 0 || columns[0].RunsText() is not { } title) return null;
        var artwork = ArtworkOf(renderer);
        var detailColumns = columns.Skip(1).ToList();

        if (BrowseEndpointIn(renderer.At("navigationEndpoint")) is { } browse)
        {
            switch (browse.PageType)
            {
                case PageType.Artist or PageType.UserChannel:
                    return new MusicItem.OfArtist(new ArtistItem(
                        Id: browse.BrowseId,
                        Name: title,
                        Artwork: artwork,
                        DetailText: DetailText(detailColumns, dropTypeWord: true, anyTypeWord: typeWordFirst)));
                case PageType.Album:
                    var info = SongInfoOf(JoinedRuns(detailColumns), skipTypeSpec: true, anyTypeWord: typeWordFirst);
                    return new MusicItem.OfAlbum(new AlbumItem(
                        Id: browse.BrowseId,
                        PlaylistId: WatchEndpointIn(PlayNavigation(renderer))?.PlaylistId,
                        Title: title,
                        Artists: info.Artists,
                        Year: info.Year,
                        TypeText: info.TypeText,
                        Artwork: artwork,
                        IsExplicit: IsExplicit(renderer)));
                case PageType.Playlist or PageType.Podcast:
                    return new MusicItem.OfPlaylist(new PlaylistItem(
                        Id: PlaylistId(browse.BrowseId),
                        Title: title,
                        DetailText: DetailText(detailColumns, dropTypeWord: false),
                        Artwork: artwork));
            }
            // Generic: episode rows link their title to an episode page; they still play.
        }
        return SongItem(ResponsiveSong(renderer, title, columns, artwork, typeWordFirst));
    }

    /// The text of the second and later columns, joined: "Playlist • YouTube Music • 51 songs".
    public static string? DetailText(IReadOnlyList<JsonElement> columns, bool dropTypeWord, bool anyTypeWord = false)
    {
        IEnumerable<JsonElement> runs = JoinedRuns(columns);
        if (dropTypeWord && StartsWithTypeWord((IReadOnlyList<JsonElement>)runs, anyTypeWord)) runs = runs.Skip(2);
        var text = string.Concat(runs.Select(run => run.At("text").Str()));
        return text.Length > 0 ? text : null;
    }

    /// The runs of several columns as one line, with a " • " between columns.
    public static List<JsonElement> JoinedRuns(IReadOnlyList<JsonElement> columns)
    {
        var runs = new List<JsonElement>();
        foreach (var column in columns)
        {
            var columnRuns = column.Runs();
            if (columnRuns.Count == 0) continue;
            if (runs.Count > 0) runs.Add(DotRun);
            runs.AddRange(columnRuns);
        }
        return runs;
    }

    public static Song? ResponsiveSong(
        JsonElement renderer,
        string title,
        IReadOnlyList<JsonElement> columns,
        Artwork artwork,
        bool typeWordFirst = false)
    {
        var play = PlayNavigation(renderer);
        var titleNavigation = columns.Count > 0 ? columns[0].At("runs", 0, "navigationEndpoint") : default;
        var menu = MenuInfoOf(renderer);
        var videoId = play.At("watchEndpoint", "videoId").Text()
            ?? titleNavigation.At("watchEndpoint", "videoId").Text()
            ?? renderer.At("playlistItemData", "videoId").Text()
            ?? menu.RemovedVideoId;
        if (videoId == null) return null;
        var videoType = MusicVideoType(play) ?? MusicVideoType(titleNavigation);

        // Each detail column is read on its own (artists, album, plays), the first one may start with a type word.
        var artists = new List<ArtistRef>();
        AlbumRef? album = null;
        double? duration = null;
        string? countText = null, typeText = null;
        for (int offset = 1; offset < columns.Count; offset++)
        {
            var part = SongInfoOf(columns[offset].Runs(), skipTypeSpec: offset == 1, anyTypeWord: typeWordFirst);
            artists.AddRange(part.Artists);
            album ??= part.Album;
            duration ??= part.Duration;
            countText ??= part.CountText;
            typeText ??= part.TypeText;
        }
        double? fixedDuration = renderer.At("fixedColumns").Array()
            .Select(column => DurationOf(column.At("musicResponsiveListItemFixedColumnRenderer", "text").RunsText()))
            .FirstOrDefault(value => value != null);
        var kind = SongKindOf(videoType, artwork);
        var lowerType = typeText?.ToLowerInvariant();
        if (videoType == null && lowerType == "video") kind = SongKind.Video;
        else if (videoType == null && lowerType == "episode") kind = SongKind.Episode;
        if (kind == SongKind.Episode)
        {
            // "Episode • Apr 12, 2024 • Show": the date is not an artist; the show is.
            var show = EpisodeShow(columns.Skip(1).SelectMany(column => column.Runs()).ToList());
            artists = show == null ? [] : [show];
        }
        var policy = renderer.At("musicItemRendererDisplayPolicy").Str();
        return new Song(
            VideoId: videoId,
            Title: title,
            Artists: artists,
            Album: album,
            Duration: fixedDuration ?? duration,
            Artwork: artwork,
            IsExplicit: IsExplicit(renderer),
            Kind: kind,
            PlaysText: countText,
            LikeStatus: menu.LikeStatus,
            SetVideoId: renderer.At("playlistItemData", "playlistSetVideoId").Text()
                ?? play.At("watchEndpoint", "playlistSetVideoId").Text() ?? menu.SetVideoId,
            LibraryTokens: menu.LibraryTokens,
            IsAvailable: policy != "MUSIC_ITEM_RENDERER_DISPLAY_POLICY_GREY_OUT");
    }

    // Cards

    /// A card with a big cover and two lines of text: Home and artist-page carousels.
    public static MusicItem? TwoRowItem(JsonElement renderer)
    {
        if (renderer.At("title").RunsText() is not { } title) return null;
        var artwork = ArtworkOf(renderer);
        var subtitleRuns = renderer.At("subtitle").Runs();
        var subtitle = renderer.At("subtitle").RunsText();
        var navigation = renderer.At("navigationEndpoint");
        var browse = BrowseEndpointIn(renderer.At("title", "runs", 0, "navigationEndpoint")) ?? BrowseEndpointIn(navigation);

        switch (browse?.PageType)
        {
            case PageType.Album:
            {
                var info = SongInfoOf(subtitleRuns, skipTypeSpec: true);
                var typeText = info.TypeText;
                // "Album" alone (no " • ") is read as an unlinked artist: it is the type word.
                var artists = info.Artists;
                if (typeText == null && (subtitleRuns.Count == 1 || (subtitleRuns.Count == 3 && info.Year != null))
                    && artists.Count == 1 && artists[0].Id == null)
                {
                    typeText = artists[0].Name;
                    artists = [];
                }
                return new MusicItem.OfAlbum(new AlbumItem(
                    Id: browse.BrowseId,
                    PlaylistId: WatchEndpointIn(PlayNavigation(renderer))?.PlaylistId,
                    Title: title,
                    Artists: artists,
                    Year: info.Year,
                    TypeText: typeText,
                    Artwork: artwork,
                    IsExplicit: IsExplicit(renderer)));
            }
            case PageType.Artist or PageType.UserChannel:
                return new MusicItem.OfArtist(new ArtistItem(browse.BrowseId, title, artwork, subtitle));
            case PageType.Playlist or PageType.Podcast:
                return new MusicItem.OfPlaylist(new PlaylistItem(PlaylistId(browse.BrowseId), title, subtitle, artwork));
        }

        if (navigation.At("watchEndpoint", "videoId").Text() is { } videoId)
        {
            var info = SongInfoOf(subtitleRuns, skipTypeSpec: true);
            var menu = MenuInfoOf(renderer);
            var kind = SongKindOf(MusicVideoType(navigation), artwork);
            if (MusicVideoType(navigation) == null && info.TypeText?.ToLowerInvariant() == "video") kind = SongKind.Video;
            return new MusicItem.OfSong(new Song(
                VideoId: videoId,
                Title: title,
                Artists: info.Artists,
                Album: info.Album,
                Duration: info.Duration,
                Artwork: artwork,
                IsExplicit: IsExplicit(renderer),
                Kind: kind,
                PlaysText: info.CountText,
                LikeStatus: menu.LikeStatus,
                LibraryTokens: menu.LibraryTokens));
        }
        var mixId = navigation.At("watchPlaylistEndpoint", "playlistId").Text()
            ?? navigation.At("watchEndpoint", "playlistId").Text();
        // A mix that only plays ("My Supermix").
        return mixId == null ? null : new MusicItem.OfPlaylist(new PlaylistItem(mixId, title, subtitle, artwork));
    }

    /// The show of an episode row: the run linking to the show page, or else the last run that is not a date.
    public static ArtistRef? EpisodeShow(IReadOnlyList<JsonElement> runs)
    {
        var linked = runs.FirstOrDefault(run =>
            run.At("navigationEndpoint", "browseEndpoint", "browseId").Str()?.StartsWith("MPSP", StringComparison.Ordinal) == true);
        if (linked.At("text").Text() is { } show) return new ArtistRef(show);
        var name = runs.Skip(2)
            .Where(run => !IsSeparator(run))
            .Select(run => run.At("text").Text())
            .LastOrDefault(text => text != null && !IsDateText(text) && !IsCountText(text) && !IsDurationText(text));
        return name == null ? null : new ArtistRef(name);
    }

    private static readonly string[] Months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"];

    /// "Apr 12, 2024", "Jan 23", "1d ago", "3 weeks ago": a release date of an episode.
    public static bool IsDateText(string text)
    {
        var lower = text.ToLowerInvariant();
        if (lower.EndsWith(" ago", StringComparison.Ordinal) || lower is "today" or "yesterday") return true;
        var words = lower.Replace(",", "").Split(' ', StringSplitOptions.RemoveEmptyEntries);
        if (words.Length is not (2 or 3) || !Months.Any(month => words[0].StartsWith(month, StringComparison.Ordinal))) return false;
        return words.Skip(1).All(word => word.All(char.IsAsciiDigit));
    }

    /// A podcast episode row (title, show, date, duration).
    public static Song? MultiRowItem(JsonElement renderer)
    {
        if (renderer.At("title").RunsText() is not { } title) return null;
        var onTap = renderer.At("onTap");
        var play = PlayNavigation(renderer);
        var videoId = onTap.At("watchEndpoint", "videoId").Text() ?? play.At("watchEndpoint", "videoId").Text();
        if (videoId == null) return null;
        var show = renderer.At("secondTitle", "runs", 0).At("text").Text();
        var durationText = renderer.At("playbackProgress", "musicPlaybackProgressRenderer", "durationText").Runs()
            .Select(run => run.At("text").Str())
            .FirstOrDefault(text => text != null && !text.Contains('•'));
        var subtitle = renderer.At("subtitle", "runs", 0, "text").Text();
        return new Song(
            VideoId: videoId,
            Title: title,
            Artists: show == null ? [] : [new ArtistRef(show)],
            Duration: DurationOf(durationText),
            Artwork: ArtworkOf(renderer),
            IsExplicit: IsExplicit(renderer),
            Kind: SongKind.Episode,
            PlaysText: subtitle != null && IsCountText(subtitle) ? subtitle : null);
    }

    // Queue rows

    /// A row of the "Up next" queue.
    public static Song? PanelSong(JsonElement renderer)
    {
        var videoId = renderer.At("videoId").Text() ?? renderer.At("navigationEndpoint", "watchEndpoint", "videoId").Text();
        if (videoId == null || renderer.At("title").RunsText() is not { } title) return null;
        var info = SongInfoOf(renderer.At("longBylineText").Runs(), skipTypeSpec: false);
        var artwork = ArtworkList(renderer.At("thumbnail"));
        var videoType = MusicVideoType(renderer.At("navigationEndpoint"));
        var menu = MenuInfoOf(renderer);
        var artists = info.Artists;
        if (artists.Count == 0 && renderer.At("shortBylineText").RunsText() is { } byline) artists = [new ArtistRef(byline)];
        return new Song(
            VideoId: videoId,
            Title: title,
            Artists: artists,
            Album: info.Album,
            Duration: DurationOf(renderer.At("lengthText").RunsText()) ?? info.Duration,
            Artwork: artwork,
            IsExplicit: IsExplicit(renderer),
            Kind: SongKindOf(videoType, artwork),
            // The queue's byline counts likes for videos ("49K likes"), which is not a play count.
            PlaysText: info.CountText?.ToLowerInvariant().Contains("like") == true ? null : info.CountText,
            LikeStatus: menu.LikeStatus,
            SetVideoId: renderer.At("playlistSetVideoId").Text()
                ?? renderer.At("navigationEndpoint", "watchEndpoint", "playlistSetVideoId").Text(),
            LibraryTokens: menu.LibraryTokens,
            IsAvailable: !renderer.At("unplayableText").Exists());
    }
}
