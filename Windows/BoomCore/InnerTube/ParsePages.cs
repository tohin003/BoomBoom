using System.Text.Json;

namespace BoomBoom.Core;

// Whole pages with a header: albums, artists, playlists; and the player's queue, lyrics and the account menu.
internal static partial class Parse
{
    /// An artist page, and the channel its "Subscribe" button acts on (which can differ from the page's own id).
    public sealed record ParsedArtistPage(ArtistPage Page, string? SubscribeChannelId);

    public static AlbumPage? AlbumPageOf(JsonElement response, string browseId)
    {
        // Two-column layout (2024 on): header in the first tab, tracks in secondaryContents.
        var header = TwoColumnHeader(response).At("musicResponsiveHeaderRenderer");
        var buttons = header.At("buttons").Array();
        IReadOnlyList<JsonElement> artistRuns = header.At("straplineTextOne").Runs();
        if (!header.Exists())
        {
            // Single-column layout: header.musicDetailHeaderRenderer, buttons in its menu.
            header = response.At("header", "musicDetailHeaderRenderer");
            buttons = header.At("menu", "menuRenderer", "topLevelButtons").Array();
            artistRuns = [];
        }
        if (header.At("title").RunsText() is not { } title) return null;

        var subtitleRuns = header.At("subtitle").Runs();
        var info = SongInfoOf(subtitleRuns, skipTypeSpec: true);
        var artists = SongInfoOf(artistRuns, skipTypeSpec: false).Artists;
        if (artists.Count == 0) artists = info.Artists;
        var typeText = info.TypeText ?? (subtitleRuns.Count == 1 ? subtitleRuns[0].At("text").Text() : null);

        string? albumPlaylistId = null;
        foreach (var button in buttons)
        {
            var play = button.At("musicPlayButtonRenderer", "playNavigationEndpoint");
            if (!play.Exists()) play = button.At("buttonRenderer", "navigationEndpoint");
            albumPlaylistId = WatchEndpointIn(play)?.PlaylistId;
            if (albumPlaylistId != null) break;
        }

        IReadOnlyList<Song> tracks = [];
        var shelfSections = new List<JsonElement>();
        foreach (var section in SectionList(response).Contents)
        {
            var shelf = section.At("musicShelfRenderer");
            if (tracks.Count == 0 && shelf.Exists()) tracks = Songs(shelf.At("contents").Array());
            else shelfSections.Add(section);
        }
        if (albumPlaylistId == null
            && response.At("microformat", "microformatDataRenderer", "urlCanonical").Str() is { } canonical)
        {
            albumPlaylistId = QueryItem(canonical, "list");
        }

        var artwork = ArtworkOf(header);
        var album = new AlbumItem(
            Id: browseId,
            PlaylistId: albumPlaylistId,
            Title: title,
            Artists: artists,
            Year: info.Year,
            TypeText: typeText,
            Artwork: artwork,
            IsExplicit: IsExplicit(header));
        // Album rows leave out what the header says: fill it in.
        var albumRef = new AlbumRef(title, browseId);
        var filled = tracks.Select(track => track with
        {
            Artists = track.Artists.Count == 0 ? artists : track.Artists,
            Album = track.Album ?? albumRef,
            Artwork = track.Artwork.IsEmpty ? artwork : track.Artwork,
        }).ToList();
        return new AlbumPage(
            Album: album,
            Description: header.At("description", "musicDescriptionShelfRenderer", "description").RunsText()
                ?? header.At("description").RunsText(),
            StatsText: header.At("secondSubtitle").RunsText(),
            Tracks: filled,
            Shelves: Shelves(shelfSections),
            LikeStatus: ToggleLikeStatus(buttons));
    }

    /// The value of the first query item called name in a URL, percent-decoded. A + is a plus here, not a space.
    public static string? QueryItem(string url, string name)
    {
        var whole = url.Split('#')[0];
        int mark = whole.IndexOf('?');
        if (mark < 0 || mark == whole.Length - 1) return null;
        foreach (var pair in whole[(mark + 1)..].Split('&'))
        {
            int equals = pair.IndexOf('=');
            if ((equals < 0 ? pair : pair[..equals]) != name) continue;
            var value = equals < 0 ? "" : pair[(equals + 1)..];
            return RemovingPercentEncoding(value) ?? value;
        }
        return null;
    }

    // Artist

    public static ParsedArtistPage? ArtistPageOf(JsonElement response, string browseId)
    {
        if (response.At("header").SoleEntry() is not var (_, header)) return null;
        if (header.At("title").RunsText() is not { } name) return null;
        var subscribe = header.At("subscriptionButton", "subscribeButtonRenderer");
        var banner = ArtworkOf(header);
        var foreground = ArtworkList(header.At("foregroundThumbnail", "musicThumbnailRenderer", "thumbnail"));
        var subscribers = subscribe.At("longSubscriberCountText").RunsText() ?? subscribe.At("subscriberCountText").RunsText();
        // The button shows a bare count ("4.68M").
        if (subscribers != null && subscribers.All(c => !char.IsLetter(c) || "KMBkmb".Contains(c))) subscribers += " subscribers";
        var monthly = header.At("monthlyListenerCount").RunsText();

        // Album and single cards on an artist page name only the year: they are this artist's.
        var pageArtist = new ArtistRef(name, browseId);
        var shelves = Shelves(SectionList(response).Contents).Select(shelf => shelf with
        {
            Items = shelf.Items.Select(item => item.AsAlbum is { Artists.Count: 0 } album
                ? new MusicItem.OfAlbum(album with { Artists = [pageArtist] })
                : item).ToList(),
        }).ToList();
        var page = new ArtistPage(
            Artist: new ArtistItem(browseId, name, foreground.IsEmpty ? banner : foreground, monthly ?? subscribers),
            Banner: banner,
            Description: header.At("description").RunsText() ?? shelves.FirstOrDefault(s => s.Layout == ShelfLayout.Text)?.Text,
            SubscribersText: subscribers,
            MonthlyListenersText: monthly,
            IsSubscribed: subscribe.At("subscribed").Bool() ?? false,
            Shuffle: WatchEndpointIn(header.At("playButton", "buttonRenderer", "navigationEndpoint")),
            Radio: WatchEndpointIn(header.At("startRadioButton", "buttonRenderer", "navigationEndpoint")),
            Shelves: shelves);
        return new ParsedArtistPage(page, subscribe.At("channelId").Text());
    }

    // Playlist

    public static PlaylistPage? PlaylistPageOf(JsonElement response, string playlistId)
    {
        var headerSection = TwoColumnHeader(response);
        bool isEditable = false;
        var header = headerSection.At("musicResponsiveHeaderRenderer");
        if (!header.Exists())
        {
            var editable = headerSection.At("musicEditablePlaylistDetailHeaderRenderer");
            if (editable.Exists())
            {
                isEditable = true;
                header = editable.At("header", "musicResponsiveHeaderRenderer");
            }
        }
        if (!header.Exists())
        {
            // Single-column layout.
            var editable = response.At("header", "musicEditablePlaylistDetailHeaderRenderer");
            isEditable = editable.Exists();
            header = isEditable
                ? editable.At("header", "musicDetailHeaderRenderer")
                : response.At("header", "musicDetailHeaderRenderer");
        }

        JsonElement trackShelf = default;
        var shelfSections = new List<JsonElement>();
        foreach (var section in SectionList(response).Contents)
        {
            var shelf = section.At("musicPlaylistShelfRenderer");
            if (!shelf.Exists()) shelf = section.At("musicShelfRenderer");
            if (!trackShelf.Exists() && shelf.Exists()) trackShelf = shelf;
            else shelfSections.Add(section);
        }
        var rows = trackShelf.At("contents").Array();
        var tracks = Songs(rows);
        var title = header.At("title").RunsText() ?? (tracks.Count == 0 ? null : PageTitle(response));
        if (title == null) return null;

        var facepile = header.At("facepile", "avatarStackViewModel");
        var authorName = header.At("straplineTextOne").RunsText() ?? facepile.At("text", "content").Text()
            ?? header.At("subtitle").Runs()
                .FirstOrDefault(run => run.At("navigationEndpoint", "browseEndpoint").Exists()).At("text").Text();
        var authorArtwork = ArtworkOf(header.At("straplineThumbnail"));
        if (authorArtwork.IsEmpty)
        {
            var thumbnails = new List<Thumbnail>();
            foreach (var avatar in facepile.At("avatars").Array())
            {
                foreach (var source in avatar.At("avatarViewModel", "image", "sources").Array())
                {
                    if (source.At("url").Text() is not { } url) continue;
                    thumbnails.Add(new Thumbnail(url, source.At("width").Int() ?? 0, source.At("height").Int() ?? 0));
                }
            }
            authorArtwork = new Artwork(thumbnails);
        }
        var id = trackShelf.At("playlistId").Text() ?? playlistId;
        return new PlaylistPage(
            Playlist: new PlaylistItem(id, title, header.At("subtitle").RunsText(), ArtworkOf(header)),
            Description: header.At("description", "musicDescriptionShelfRenderer", "description").RunsText()
                ?? header.At("description").RunsText(),
            AuthorName: authorName,
            AuthorArtwork: authorArtwork.IsEmpty ? null : authorArtwork,
            StatsText: header.At("secondSubtitle").RunsText(),
            Tracks: tracks,
            Continuation: Continuation(trackShelf, rows),
            IsEditable: isEditable,
            LikeStatus: ToggleLikeStatus(header.At("buttons").Array()),
            Shelves: Shelves(shelfSections));
    }

    public static List<Song> Songs(IReadOnlyList<JsonElement> wrappers) =>
        wrappers.Select(wrapper => Item(wrapper)?.AsSong).OfType<Song>().ToList();

    /// The next token of a playlist page's section list (related playlists, suggestions), if any.
    public static string? SectionContinuation(JsonElement response)
    {
        foreach (var entry in SectionList(response).Continuations.Array())
        {
            if (entry.At("nextContinuationData", "continuation").Text() is { } token) return token;
        }
        return null;
    }

    public static SongsContinuation? SongsContinuationOf(JsonElement response) =>
        ContinuationPage(response) is { } page ? new SongsContinuation(Songs(page.Items), page.Token) : null;

    // Watch queue

    public static WatchQueue? WatchQueueOf(JsonElement response, WatchEndpoint requested)
    {
        var tabs = response.At("contents", "singleColumnMusicWatchNextResultsRenderer", "tabbedRenderer",
            "watchNextTabbedResultsRenderer", "tabs").Array();
        if (tabs.Count == 0) return null;
        string? lyrics = null, related = null;
        foreach (var tab in tabs)
        {
            var renderer = tab.At("tabRenderer");
            if (renderer.At("unselectable").Bool() == true) continue;
            if (BrowseEndpointIn(renderer.At("endpoint")) is not { } browse) continue;
            var rawType = renderer.At("endpoint", "browseEndpoint", "browseEndpointContextSupportedConfigs",
                "browseEndpointContextMusicConfig", "pageType").Str();
            if (rawType == "MUSIC_PAGE_TYPE_TRACK_LYRICS" || browse.BrowseId.StartsWith("MPLY", StringComparison.Ordinal))
            {
                lyrics = browse.BrowseId;
            }
            else if (rawType == "MUSIC_PAGE_TYPE_TRACK_RELATED" || browse.BrowseId.StartsWith("MPTR", StringComparison.Ordinal))
            {
                related = browse.BrowseId;
            }
        }
        var panel = tabs[0].At("tabRenderer", "content", "musicQueueRenderer", "content", "playlistPanelRenderer");
        var rows = panel.At("contents").Array();
        // The songs and the place of the selected one are gathered together: a row that does not make a song (no
        // video id, say) must not shift the selected song's place among those that do.
        var songs = new List<Song>();
        int? selected = null;
        foreach (var row in rows)
        {
            if (Item(row)?.AsSong is not { } song) continue;
            var renderer = row.At("playlistPanelVideoRenderer");
            if (!renderer.Exists()) renderer = row.At("playlistPanelVideoWrapperRenderer", "primaryRenderer", "playlistPanelVideoRenderer");
            if (selected == null && renderer.At("selected").Bool() == true) selected = songs.Count;
            songs.Add(song);
        }
        var currentVideoId = response.At("currentVideoEndpoint", "watchEndpoint", "videoId").Text() ?? requested.VideoId;
        if (selected == null && currentVideoId != null)
        {
            int found = songs.FindIndex(song => song.VideoId == currentVideoId);
            if (found >= 0) selected = found;
        }
        return new WatchQueue(
            Songs: songs,
            CurrentIndex: Math.Min(selected ?? 0, Math.Max(songs.Count - 1, 0)),
            PlaylistId: panel.At("playlistId").Text()
                ?? response.At("currentVideoEndpoint", "watchEndpoint", "playlistId").Text()
                ?? requested.PlaylistId,
            Continuation: Continuation(panel, rows),
            LyricsBrowseId: lyrics,
            RelatedBrowseId: related);
    }

    // Lyrics

    public static Lyrics? LyricsOf(JsonElement response)
    {
        // Timed lyrics, when an answer carries them (the mobile clients do; the web client has so far not).
        var timed = response.At("contents", "elementRenderer", "newElement", "type", "componentType", "model",
            "timedLyricsModel", "lyricsData");
        var timedLines = new List<Lyrics.Line>();
        foreach (var line in timed.At("timedLyricsData").Array())
        {
            if (line.At("lyricLine").Str() is not { } text) continue;
            timedLines.Add(new Lyrics.Line(text, line.At("cueRange", "startTimeMilliseconds").Double() / 1000));
        }
        if (timedLines.Count > 0) return new Lyrics(timedLines, timed.At("sourceMessage").Text());

        foreach (var section in SectionList(response).Contents)
        {
            var shelf = section.At("musicDescriptionShelfRenderer");
            if (shelf.At("description").RunsText() is { } text)
            {
                var lines = text.Replace("\r\n", "\n").Split('\n').Select(line => new Lyrics.Line(line)).ToList();
                return new Lyrics(lines, shelf.At("footer").RunsText());
            }
            if (section.At("messageRenderer").Exists() || section.At("itemSectionRenderer", "contents", 0, "messageRenderer").Exists())
            {
                return new Lyrics([]);
            }
        }
        return null;
    }

    // Moods and genres

    public static IReadOnlyList<ChipGroup> ChipGroups(JsonElement response)
    {
        var groups = new List<ChipGroup>();
        foreach (var section in SectionList(response).Contents)
        {
            if (section.SoleEntry() is not var (_, body)) continue;
            var tiles = NavigationChips(section);
            if (tiles.Count == 0) continue;
            var title = body.At("header", "gridHeaderRenderer", "title").RunsText()
                ?? body.At("header", "musicCarouselShelfBasicHeaderRenderer", "title").RunsText() ?? "";
            groups.Add(new ChipGroup(title, tiles));
        }
        return ValueList.Of(groups);
    }

    // Account

    public static Account? AccountOf(JsonElement response)
    {
        var header = response.At("actions", 0, "openPopupAction", "popup", "multiPageMenuRenderer", "header", "activeAccountHeaderRenderer");
        if (header.At("accountName").RunsText() is not { } name) return null;
        // The account menu does not say whether the listener has Premium in a way this client can rely on.
        return new Account(name, header.At("channelHandle").RunsText(), ArtworkList(header.At("accountPhoto")), IsPremium: false);
    }
}
